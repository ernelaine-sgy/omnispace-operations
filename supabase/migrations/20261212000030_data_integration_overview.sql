-- Milestone 7 / migration 30: what the Data Integration screen reads about each connection (Super Admin only).
-- One read-only function, so the screen never needs table grants on org.org_connection columns that Executives must
-- not see (endpoint, sync e-mail, key). Nothing secret is returned: the password stays in Vault, the publishable key
-- is shown masked, and only the Vault id's PRESENCE is reported.
--
-- next_sync_at follows the runner's own rule (integration.due_connections) on the 5-minute pg_cron tick:
--   disabled -> NULL;  never synced, Sync now requested, or already due -> the next 5-minute tick;
--   otherwise last success + schedule, rounded UP to a 5-minute tick.

create function api.admin_connection_overview() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_now timestamptz := now(); v_tick timestamptz;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.has_role('super_admin') then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  v_tick := date_bin('5 minutes', v_now, timestamptz '2000-01-01') + interval '5 minutes';
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'org_key', o.org_key, 'org_code', o.org_code, 'org_name', o.org_name, 'registry_status', o.registry_status,
      'transport', coalesce(c.transport, 'none'), 'endpoint', c.endpoint,
      'publishable_key_masked', case when c.publishable_key is null then null
                                     else left(c.publishable_key, 18) || '…' || right(c.publishable_key, 4) end,
      'sync_email', c.sync_email, 'password_stored', c.vault_secret_id is not null,
      'is_enabled', coalesce(c.is_enabled, false), 'status', coalesce(c.status, 'not_configured'), 'schedule_minutes', c.schedule_minutes,
      'last_success_at', c.last_success_at, 'last_check_at', c.last_check_at, 'last_check_result', c.last_check_result,
      'last_error_code', c.last_error_code, 'sync_requested_at', c.sync_requested_at,
      'source_system_active', coalesce(s.is_active, false),
      'running', exists (select 1 from integration.sync_batch b where b.org_key = o.org_key and b.status in ('queued','running')),
      'next_sync_at', case
          when not coalesce(c.is_enabled, false) then null
          when c.last_success_at is null or c.sync_requested_at is not null
               or c.last_success_at + make_interval(mins => c.schedule_minutes) <= v_now then v_tick
          else date_bin('5 minutes', c.last_success_at + make_interval(mins => c.schedule_minutes) - interval '1 microsecond',
                        timestamptz '2000-01-01') + interval '5 minutes' end,
      'open_quarantine', (select count(*) from integration.quarantine_record q where q.org_key = o.org_key and q.status in ('open','replay_requested')),
      'failed_batches_24h', (select count(*) from integration.sync_batch b where b.org_key = o.org_key and b.status = 'failed'
                               and b.queued_at > v_now - interval '24 hours'),
      'last_capability', (select jsonb_build_object('captured_at', k.captured_at, 'contract_version', k.contract_version,
                                                    'order_time_precision', k.order_time_precision, 'tax_basis', k.tax_basis, 'supports', k.supports)
                            from org.org_capability k where k.org_key = o.org_key order by k.captured_at desc limit 1),
      'reconciliation', (select jsonb_build_object('days', count(*), 'match', count(*) filter (where r.status = 'match'),
                                                   'mismatch', count(*) filter (where r.status = 'mismatch'),
                                                   'no_control_total', count(*) filter (where r.status = 'no_control_total'))
                           from integration.reconciliation r where r.org_key = o.org_key))
      order by o.org_key)
    from org.organization o
    left join org.org_connection c on c.org_key = o.org_key   -- ZPU (pending) has no connection row and is still listed
    left join org.source_system s on s.org_key = o.org_key), '[]'::jsonb);
end $$;
revoke all on function api.admin_connection_overview() from public, anon;
grant execute on function api.admin_connection_overview() to authenticated;

select audit.write_event('migration.data_integration_overview', 'api', null, null, 'success',
  '{"milestone":7,"function":"api.admin_connection_overview (Super Admin, read-only, no secrets)"}'::jsonb, 'system');
