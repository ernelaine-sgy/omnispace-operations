-- Migration 59: honest data freshness and an alert when a sync fails (system review I-06, DI-05 and Phase 3 "failure
-- alerts").
--
-- 1. api.data_freshness_v1(): for each organization, when the warehouse last checked it (org_connection.last_success_at,
--    which the bridge sets on every run even when nothing new arrived) and, separately, when new records last
--    arrived (the newest batch that loaded rows) and when new sales last arrived. Screens show both, so "the sync ran"
--    is never read as "new data arrived".
-- 2. A sync_failed rule in the Action Center: when an organization's last warehouse run failed, Super Admins get an
--    insight and a bell notification at the end of that same run (the bridge evaluates the rules after every run), and
--    it clears by itself when the next run succeeds. The rule is added by wrapping decision.signals(): the migration 42
--    function is kept unchanged as decision.signals_base() and the new decision.signals() adds the sync signals.
-- Rollback: supabase/rollback/rollback_m59_data_freshness_and_sync_alerts.sql.

-- ---------------------------------------------------------------- 1. freshness
create function api.data_freshness_v1()
returns table (org_code text, org_name text, sync_enabled boolean, sync_status text, last_sync_at timestamptz,
               last_error_code text, newest_data_at timestamptz, newest_sales_at timestamptz, last_sales_day date)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(app.is_active(), false) then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  return query
  select o.org_code::text, o.org_name::text, c.is_enabled, c.status, c.last_success_at, c.last_error_code,
         (select max(b.finished_at) from integration.sync_batch b
           where b.org_key = o.org_key and b.status in ('succeeded', 'partial') and b.records_accepted > 0),
         (select max(b.finished_at) from integration.sync_batch b
           where b.org_key = o.org_key and b.entity = 'order_lines' and b.status in ('succeeded', 'partial')
             and b.records_accepted > 0),
         decision.last_sales_day(o.org_key)
    from org.organization o
    left join org.org_connection c on c.org_key = o.org_key
   where o.registry_status <> 'pending' and app.can_see_org(o.org_key)
   order by o.org_code;
end $$;
revoke all on function api.data_freshness_v1() from public, anon;
grant execute on function api.data_freshness_v1() to authenticated;
comment on function api.data_freshness_v1() is
  'Per organization: last warehouse check (last_sync_at) and, separately, when new records and new sales last arrived.';

-- ---------------------------------------------------------------- 2. sync_failed rule
insert into decision.insight_rule (rule_code, rule_name, description, metric_code, audience, params) values
('sync_failed', 'Warehouse sync failed',
 'The last warehouse run for an organization failed, so its new records did not arrive. Clears when a run succeeds.',
 null, 'data', '{"suppress_days":1}');

alter function decision.signals() rename to signals_base;

create function decision.signals() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare out jsonb := decision.signals_base(); o record; L date;
begin
  if exists (select 1 from decision.insight_rule where rule_code = 'sync_failed' and enabled) then
    for o in select g.org_key, g.org_code, g.org_name, c.last_check_at, c.last_success_at, c.last_error_code
               from org.organization g join org.org_connection c on c.org_key = g.org_key
              where g.registry_status <> 'pending' and c.is_enabled and c.status = 'failed'
              order by g.org_code loop
      L := decision.last_sales_day(o.org_key);
      out := out || jsonb_build_object('rule_code', 'sync_failed', 'org_key', o.org_key, 'subject', 'store',
        'title', format('%s warehouse sync failed', o.org_name),
        'summary', format('The last warehouse run for %s failed%s, so new records from it did not arrive. Its figures stop at %s until a run succeeds.',
                          o.org_name, coalesce(' (' || o.last_error_code || ')', ''),
                          coalesce(to_char(L, 'DD Mon YYYY'), 'no sales day')),
        'severity', 'high', 'impact_php', null,
        'evidence', jsonb_build_object('failed_at', o.last_check_at, 'error_code', o.last_error_code,
                                       'last_success_at', o.last_success_at, 'last_sales_day', L),
        'investigate', jsonb_build_object('view', 'integration', 'org', o.org_code));
    end loop;
  end if;
  return out;
end $$;

revoke all on function decision.signals(), decision.signals_base() from public, anon, authenticated;

select audit.write_event('migration.data_freshness_and_sync_alerts', 'migration', '59', null, 'success',
  '{"adds":"api.data_freshness_v1, rule sync_failed"}'::jsonb, 'system');
