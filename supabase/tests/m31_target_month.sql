-- Migration 31 acceptance tests: target_month in the contract's own format ("YYYY-MM-01") loads; the older
-- "YYYY-MM" still loads; anything else is still quarantined. One transaction, ALWAYS rolled back.
begin;
grant omnispace_worker to current_user;
create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;

create temp table s (name text primary key, val uuid);
insert into s select 'b', integration.open_batch(o.org_key, ss.source_system_key, 'targets', 'backfill',
                                                 '2026-01-01', null, '2026-12-31')
  from org.organization o join org.source_system ss using (org_key) where o.org_code = 'KPOP';
create function pg_temp.t(id text, month text) returns jsonb language sql as $$
  select jsonb_build_object('source_target_id', id, 'target_month', month, 'metric', 'net_sales', 'target_amount', '12703000.00',
                            'currency_code', 'PHP', 'organization_code', 'KPOP', 'source_updated_at', '2026-09-30T16:00:00.000Z') $$;
create temp table r as select integration.load_page((select val from s where name = 'b'), jsonb_build_object(
  'entity', 'targets', 'contract_version', '1.3', 'count', 5, 'data', jsonb_build_array(
    pg_temp.t('11', '2026-10-01'), pg_temp.t('12', '2026-11'), pg_temp.t('13', '2026-12-15'),
    pg_temp.t('14', '2026-13-01'), pg_temp.t('15', '2026-12-01')))) as res;

select pg_temp.chk((select target_month_key = 20261001 and target_amount_php = 12703000 from core.fact_targets where source_target_id = '11'),
                   'a contract-format target month (2026-10-01) loads on the first day of that month');
select pg_temp.chk((select target_month_key = 20261101 from core.fact_targets where source_target_id = '12'),
                   'the older YYYY-MM form still loads');
select pg_temp.chk((select target_month_key = 20261201 from core.fact_targets where source_target_id = '15'),
                   'December 2026 loads from 2026-12-01');
select pg_temp.chk((select count(*) = 2 from integration.raw_record where source_id in ('13','14')
                     and status = 'rejected' and reject_reasons ? 'BAD_TARGET_MONTH'),
                   'a mid-month day (2026-12-15) and a month 13 are still quarantined as BAD_TARGET_MONTH');
select pg_temp.chk((select (res ->> 'loaded')::int = 3 and (res ->> 'rejected')::int = 2 from r), 'the page summary counts 3 loaded and 2 rejected');
select pg_temp.chk((select count(*) = 0 from core.fact_targets where source_target_id in ('13','14')), 'rejected targets write no fact rows');
-- the rest of the loader is unchanged: a sale line still validates the same way
select pg_temp.chk(cardinality(integration._validate('targets', pg_temp.t('x', '2026-10'), 'KPOP', false)) = 0
                   and cardinality(integration._validate('targets', pg_temp.t('x', '2026-10-01'), 'KPOP', false)) = 0
                   and cardinality(integration._validate('targets', pg_temp.t('x', '2026-10-02'), 'KPOP', false)) = 1,
                   '_validate accepts YYYY-MM and YYYY-MM-01 only');
select pg_temp.chk((select count(*) = 0 from pg_proc p where p.oid in ('integration._validate(text,jsonb,text,boolean)'::regprocedure,
                     'integration._apply(text,smallint,uuid,jsonb)'::regprocedure)
                     and (has_function_privilege('authenticated', p.oid, 'EXECUTE') or has_function_privilege('anon', p.oid, 'EXECUTE'))),
                   'the replaced functions are still not callable by anon or authenticated');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M31 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M31 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
