-- Migration 64 acceptance tests: approved targets on the target screens, inline policies on the v1.4 facts, one entry
-- per payment method. One transaction, ALWAYS rolled back.
begin;
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, stmt text, p_role text default 'authenticated') returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', 'aal1', 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;

create temp table k (name text primary key, val text);
insert into k values ('admin', 'eeeeeeee-0000-0000-0000-000000000641'), ('exec', 'eeeeeeee-0000-0000-0000-000000000642'),
                     ('store', 'eeeeeeee-0000-0000-0000-000000000643');
insert into k select 'psg', org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
grant select on k to authenticated, omnispace_worker;
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m64.test' from k where name in ('admin', 'exec', 'store');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true, role = 'executive' where id = pg_temp.uid('exec');
update app.profiles set is_active = true, role = 'store_user', org_key = pg_temp.k('psg')::smallint where id = pg_temp.uid('store');

-- 1. targets ----------------------------------------------------------------
insert into reporting.kpi_target (scope, kpi_code, target_month, target_value, note)
values ('PSG', 'net_sales', '2026-12-01', 4280000, 'm64'), ('KPOP', 'net_sales', '2026-12-01', 262000, 'm64'),
       ('ALL', 'net_sales', '2026-12-01', 9999999, 'm64'), ('PSG', 'completed_orders', '2026-12-01', 500, 'm64');
select pg_temp.chk((select target_amount_php from reporting.v_target_vs_actual
                     where org_code = 'PSG' and metric = 'net_sales' and target_month_key = 20261201) = 4280000,
                   'an approved monthly net sales target shows on the target screens');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'),
                   $q$select count(*)::text from api.v_target_vs_actual where target_month_key = 20261201$q$) = '2',
                   'an Executive sees the approved targets of both organizations (and no group or non-sales target row)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('store'),
                   $q$select string_agg(org_code, ',') from api.v_target_vs_actual where target_month_key = 20261201$q$) = 'PSG',
                   'a store user sees only their own organization''s target');
insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
select o.org_key, s.source_system_key, 'targets', 'incremental', '2026-01-01', '2026-12-31'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'PSG';
insert into core.fact_targets (org_key, target_month_key, metric, source_target_id, target_amount, currency_code,
                               fx_rate_to_php, source_updated_at, batch_id)
values (pg_temp.k('psg')::smallint, 20261201, 'net_sales', 'T-1', 5000000, 'PHP', 1, now(),
        (select batch_id from integration.sync_batch where entity = 'targets' order by started_at desc nulls last limit 1));
select pg_temp.chk((select string_agg(target_amount_php::text, ',') from reporting.v_target_vs_actual
                     where org_code = 'PSG' and metric = 'net_sales' and target_month_key = 20261201) = '5000000.00',
                   'a target the organization sends itself wins over an approved one for the same month, shown once');

-- 2. policies ---------------------------------------------------------------
select pg_temp.chk((select count(*) from pg_policies
                     where schemaname = 'core' and policyname in ('v14_receipt_select','v14_movement_select','v14_promo_select')
                       and qual like '%SELECT app.has_role(''super_admin''::text)%'
                       and qual not like '%can_see_org%') = 3,
                   'the three v1.4 policies check roles once per query instead of once per row');
insert into core.fact_inventory_movements (org_key, source_movement_id, source_variant_id, movement_type, quantity_delta,
                                           movement_timestamp)
select pg_temp.k(o)::smallint, 'M64-' || o, 'V-1', 'sale', -1, now() from unnest(array['psg','kpop']) o;
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'),
                   $q$select count(*)::text from core.fact_inventory_movements where source_movement_id like 'M64-%'$q$) = '2'
               and pg_temp.run_as(pg_temp.uid('store'),
                   $q$select count(*)::text from core.fact_inventory_movements where source_movement_id like 'M64-%'$q$) = '1',
                   'who sees stock movements is unchanged: an Executive sees both, a store user only their own');

-- 3. payment methods --------------------------------------------------------
select pg_temp.chk(not exists (select 1 from core.dim_payment_method group by lower(btrim(method_name)) having count(*) > 1),
                   'no payment method is listed twice under different spellings');
insert into core.dim_payment_method (payment_type_key, method_name)
select payment_type_key, 'Bank transfer' from core.dim_payment_type where type_name = 'Unknown'
on conflict (method_name) do nothing;
select pg_temp.chk(integration._payment_method_key('BANK TRANSFER ') =
                   (select payment_method_key from core.dim_payment_method where method_name = 'Bank transfer'),
                   'a new sale with another spelling joins the existing payment method');
select pg_temp.chk((select count(*) from core.dim_payment_method where lower(method_name) = 'bank transfer') = 1,
                   'no second entry is created for it');
select pg_temp.chk(integration._payment_method_key(null) =
                   (select payment_method_key from core.dim_payment_method where method_name = 'Unknown'),
                   'a sale with no payment method still counts as Unknown');

select pg_temp.chk(exists (select 1 from audit.audit_log where action = 'migration.screen_check_fixes'),
                   'the migration is recorded in the audit log');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M64 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M64 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
