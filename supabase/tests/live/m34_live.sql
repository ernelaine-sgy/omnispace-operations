-- LIVE variant (generated from m34_olap_app.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 34 acceptance tests: report catalog and run history (20.5, FR-29, 23.7), the CSV export audit entry
-- (FR-28, 23.12) and the stock coverage report (4.5.1, 20.9). One transaction, ALWAYS rolled back. Every expected
-- number below is worked out by hand.
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, p_aal text, stmt text, p_role text default 'authenticated') returns text
language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', p_aal, 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;
create function pg_temp.w(stmt text) returns text language sql as $$ select pg_temp.run_as(null, '', stmt, 'omnispace_worker') $$;

create temp table k (name text primary key, val text);
insert into k values ('admin','eeeeeeee-0000-0000-0000-000000000001'), ('exec','eeeeeeee-0000-0000-0000-000000000002'),
                     ('pending','eeeeeeee-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m7.test' from k where name in ('admin','exec','pending');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true where id = pg_temp.uid('exec');

-- Migration 34 replaces migration 30's export log and run ledger: exactly one export log and one run history remain.
select pg_temp.chk(to_regclass('integration.report_run') is null and to_regprocedure('api.log_report_run(text,text,jsonb,integer,integer,text,text)') is null,
                   'migration 30''s run ledger and its logging function are gone');
select pg_temp.chk((select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                     where n.nspname = 'api' and p.proname = 'log_export')
                   and to_regprocedure('api.log_export(text,integer,jsonb,text)') is not null,
                   'there is exactly one export log function, the one with the row limit and known-keys check');
select pg_temp.chk(exists (select 1 from information_schema.view_column_usage where view_schema = 'api'
                                and view_name = 'v_report_runs' and table_schema = 'app' and table_name = 'report_run'),
                   'api.v_report_runs reads the report run history of this migration');
select pg_temp.chk(to_regclass('api.v_fx_rates') is not null and to_regprocedure('api.admin_trigger_backfill(text,text,timestamptz,timestamptz)') is not null,
                   'the rest of migration 30 is untouched');

-- A running batch for (org, entity), created as the worker would (queued -> running).
create function pg_temp.batch(org text, ent text) returns uuid language plpgsql as $$
declare b uuid;
begin
  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  values (pg_temp.k(org)::smallint, pg_temp.k(org || '_src')::smallint, ent, 'incremental',
          '2026-01-01T00:00:00Z', '2026-12-31T00:00:00Z') returning batch_id into b;
  update integration.sync_batch set status = 'running', started_at = now() where batch_id = b;
  return b;
end $$;
-- Close a batch the way the runner will: partial when anything was rejected, else succeeded.
create function pg_temp.finish(b uuid) returns text language plpgsql as $$
declare s text;
begin
  update integration.sync_batch set status = case when records_rejected > 0 then 'partial' else 'succeeded' end,
         finished_at = now() where batch_id = b returning status into s;
  return s;
end $$;
create function pg_temp.page(ent text, data jsonb) returns jsonb language sql as $$
  select jsonb_build_object('entity', ent, 'contract_version', '1.3', 'generated_at', '2026-12-13T00:00:00.000Z',
    'updated_since', '2026-01-01T00:00:00.000Z', 'updated_until', '2026-12-31T00:00:00.000Z', 'after_key', null,
    'count', jsonb_array_length(data), 'next', null, 'data', data) $$;
-- load as the worker; returns the summary (or ERR:...)
create function pg_temp.load(b uuid, pg jsonb) returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.w(format('select integration.load_page(%L::uuid, %L::jsonb)::text', b, pg));
  if v like 'ERR:%' then return jsonb_build_object('error', v); end if;
  return v::jsonb;
end $$;
-- a valid PSG order line; o overrides fields
create function pg_temp.ol(line_id text, order_id text, line_no int, o jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('organization_code', 'PSG', 'source_order_id', order_id, 'source_order_line_id', line_id,
    'line_no', line_no, 'order_ts', '2026-11-20T02:00:00.000Z', 'order_status', 'Completed', 'channel_type', 'Walk-in',
    'platform', null, 'region', 'Western Visayas', 'province', 'Negros Occidental', 'city', 'Bacolod City',
    'payment_method', 'GCash', 'customer_ref', 'CUST-1', 'source_product_id', 'P-1', 'quantity', 2,
    'unit_price', '500.00', 'discount_amount', '100.00', 'tax_amount', '0.00', 'shipping_fee', '0.00',
    'unit_cost', '300.00', 'cost_basis', 'standard', 'currency_code', 'PHP',
    'source_updated_at', '2026-11-20T02:00:00.000Z', 'discount_basis', 'tracked') || o $$;
create function pg_temp.line(line_id text) returns core.fact_sales_line language sql as $$
  select * from core.fact_sales_line where org_key = pg_temp.k('psg')::smallint and source_order_line_id = line_id $$;
create temp table s (name text primary key, val jsonb);
create function pg_temp.keep(n text, v jsonb) returns jsonb language sql as $$
  insert into s values (n, v) on conflict (name) do update set val = excluded.val returning val $$;

-- KPOP order line
create function pg_temp.kl(line_id text, order_id text, o jsonb default '{}') returns jsonb language sql as $$
  select pg_temp.ol(line_id, order_id, 1, '{"organization_code":"KPOP","unit_cost":null,"cost_basis":"not_tracked","discount_basis":"not_tracked","channel_type":null,"unit_price":"300.00","quantity":1,"discount_amount":"0.00","source_product_id":"K-1"}'::jsonb || o) $$;
create function pg_temp.run(org text, ent text, data jsonb) returns jsonb language plpgsql as $$
declare b uuid; r jsonb;
begin b := pg_temp.batch(org, ent); r := pg_temp.load(b, pg_temp.page(ent, data)); perform pg_temp.finish(b); return r; end $$;
create function pg_temp.refresh() returns jsonb language sql as $$ select pg_temp.w('select reporting.refresh_changed()::text')::jsonb $$;
create function pg_temp.olap(who text, dims text, meas text, mode text, filters text default '{}', lim int default 1000) returns text
language sql as $$ select pg_temp.run_as(pg_temp.uid(who), 'aal1',
  format('select api.olap(%L::text[], %L::text[], %L, %L::date, %L::date, %L::jsonb, %s)::text', dims, meas, mode, '2026-11-01', '2026-12-31', filters, lim)) $$;
create function pg_temp.psg() returns smallint language sql as $$ select pg_temp.k('psg')::smallint $$;
create function pg_temp.kpop() returns smallint language sql as $$ select pg_temp.k('kpop')::smallint $$;

update app.profiles set full_name = 'Ana Admin' where id = pg_temp.uid('admin');
update app.profiles set full_name = 'Eli Exec' where id = pg_temp.uid('exec');
-- the caller's answer to a statement, as that user
create function pg_temp.as_user(who text, stmt text) returns text language sql as $$ select pg_temp.run_as(pg_temp.uid(who), 'aal1', stmt) $$;
create function pg_temp.sc(who text, lvl text, filters text default '{}', lim int default 1000) returns text language sql as $$
  select pg_temp.as_user(who, format('select api.stock_coverage(%L, %L::jsonb, %s)::text', lvl, filters, lim)) $$;

-- ============ data ============
-- PSG: P-1 (cost 300) sold 3 units on 2026-11-20 and 1 on 2026-11-21; P-2 sold 1 on 2026-11-20; P-3 never sold.
-- Snapshot 2026-12-01: P-1 7 on hand (reorder 5), P-2 0 on hand, P-3 2 on hand (reorder 4: low stock).
select pg_temp.run('psg', 'products', jsonb_build_array(
  jsonb_build_object('source_product_id','P-1','product_name','Runner X','category','Shoes','brand','Fleet','list_price','500.00',
    'unit_cost','300.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-2','product_name','Mystery ball','list_price','1000.00','unit_cost',null,
    'cost_basis','not_tracked','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-3','product_name','Court Pro','category','Shoes','brand','Fleet','list_price','800.00',
    'unit_cost','500.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z')));
select pg_temp.run('psg', 'order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1),
  pg_temp.ol('L4', 'O1', 2, '{"quantity":1,"discount_amount":"0.00"}'),
  pg_temp.ol('L2', 'O2', 1, '{"source_product_id":"P-2","unit_price":"1000.00","quantity":1,"discount_amount":"0.00","unit_cost":null,"cost_basis":"not_tracked","channel_type":"Online"}'),
  pg_temp.ol('L3', 'O3', 1, '{"order_status":"Pending","quantity":1,"discount_amount":"0.00"}'),
  pg_temp.ol('L5', 'O4', 1, '{"quantity":1,"discount_amount":"0.00","order_ts":"2026-11-21T02:00:00.000Z"}')));
-- KPOP: K-1 sold 1 on 2026-11-20; snapshot 2026-11-25: 3 on hand, reorder 3 (low stock).
select pg_temp.run('kpop', 'order_lines', jsonb_build_array(pg_temp.kl('K1', 'KO1')));
select pg_temp.run('psg', 'inventory_snapshots', jsonb_build_array(
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-1','quantity_on_hand',7,'reorder_level',5,
    'unit_cost','300.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'),
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-2','quantity_on_hand',0,'unit_cost',null,
    'cost_basis','not_tracked','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'),
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-3','quantity_on_hand',2,'reorder_level',4,
    'unit_cost','500.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'),
  jsonb_build_object('snapshot_date','2026-11-15','source_product_id','P-1','quantity_on_hand',99,'reorder_level',5,
    'unit_cost','300.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-11-15T15:59:00.000Z')));
select pg_temp.run('kpop', 'inventory_snapshots', jsonb_build_array(
  jsonb_build_object('snapshot_date','2026-11-25','source_product_id','K-1','quantity_on_hand',3,'reorder_level',3,
    'unit_cost',null,'cost_basis','not_tracked','currency_code','PHP','source_updated_at','2026-11-25T15:59:00.000Z')));

-- ============ 1. Report catalog (20.5, 4.5.1) ============
select pg_temp.chk((select count(*) = 9 and min(report_code) = 'RPT-001' and max(report_code) = 'RPT-009' from app.report_catalog),
                   'the catalog holds the 9 reports of 4.5.1 (RPT-001 to RPT-009)');
select pg_temp.chk((select report_type = 'Inventory status' and olap_operation = 'drill-down' and default_date_range = 'latest_snapshot'
                     from app.report_catalog where report_code = 'RPT-009'), 'stock coverage is an Inventory status report (drill-down)');
select pg_temp.chk(pg_temp.as_user('exec', 'select count(*)::text from api.v_report_catalog') = '9', 'an active Executive reads the catalog');
select pg_temp.chk(pg_temp.as_user('pending', 'select count(*)::text from api.v_report_catalog') = '0', 'an inactive user reads no catalog rows');
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*)::text from api.v_report_catalog', 'anon') like 'ERR:42501%', 'anon cannot read the catalog');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'insert into app.report_catalog values (''RPT-010'',''x'',''Sales summary'',''x'',''all'',''x'',''none'',true) returning 1') like 'ERR:42501%',
                   'not even a Super Admin can add to the catalog from the browser');

-- ============ 2. Report run history (FR-29, 23.7) ============
select pg_temp.keep('run1', to_jsonb(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-003'', ''PSG'', ''2026-11-01'', ''2026-11-30'', ''PHP'')::text')));
select pg_temp.chk((select r.status = 'running' and r.run_by = pg_temp.uid('exec') and r.org_scope = pg_temp.psg() and r.date_from = '2026-11-01'
                       and r.currency = 'PHP' and r.row_count is null from app.report_run r where r.run_id::text = (select val #>> '{}' from s where name = 'run1')),
                   'starting a run saves who, when and scope before the report runs (status running)');
select pg_temp.chk(pg_temp.as_user('exec', format('select api.report_run_finish(%L, ''ready'', 12)::text', (select val #>> '{}' from s where name = 'run1'))) = '',
                   'the Executive finishes their run');
select pg_temp.chk((select status = 'ready' and row_count = 12 from app.report_run where run_id::text = (select val #>> '{}' from s where name = 'run1')),
                   'a finished run is ready with its row count');
select pg_temp.chk(pg_temp.as_user('exec', format('select api.report_run_finish(%L, ''failed'')::text', (select val #>> '{}' from s where name = 'run1'))) like 'ERR:PT400:RUN_ALREADY_FINISHED%',
                   'a finished run cannot be changed');
select pg_temp.keep('run2', to_jsonb(pg_temp.as_user('admin', 'select api.report_run_start(''RPT-009'')::text')));
select pg_temp.chk((select date_from is null and date_to is null and org_scope is null from app.report_run where run_id::text = (select val #>> '{}' from s where name = 'run2')),
                   'a run with no dates and no organization (stock coverage, all organizations) is saved');
select pg_temp.chk(pg_temp.as_user('exec', format('select api.report_run_finish(%L, ''ready'', 1)::text', (select val #>> '{}' from s where name = 'run2'))) like 'ERR:PT400:UNKNOWN_RUN%',
                   'nobody can finish another user''s run');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_finish(gen_random_uuid(), ''ready'', 1)::text') like 'ERR:PT400:UNKNOWN_RUN%',
                   'an unknown run gets the same answer');
select pg_temp.chk(pg_temp.as_user('admin', format('select api.report_run_finish(%L, ''failed'', 5, ''The warehouse refused the query'')::text', (select val #>> '{}' from s where name = 'run2'))) = '',
                   'the Super Admin marks their run failed');
select pg_temp.chk((select status = 'failed' and row_count is null from app.report_run where run_id::text = (select val #>> '{}' from s where name = 'run2')),
                   'a failed run keeps no row count');
select pg_temp.chk((select count(*) = 1 from audit.audit_log where action = 'report.run' and result = 'failed' and actor_id = pg_temp.uid('admin')
                       and entity_id = (select val #>> '{}' from s where name = 'run2') and details ->> 'reason' = 'The warehouse refused the query'
                       and details ->> 'report_code' = 'RPT-009'),
                   'a failed run writes an audit entry with the reason (23.7)');
select pg_temp.chk((select count(*) = 0 from audit.audit_log where action = 'report.run' and entity_id = (select val #>> '{}' from s where name = 'run1')),
                   'a successful run writes no audit entry (23.7 audits failures only)');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_finish(gen_random_uuid(), ''cancelled'')::text') like 'ERR:PT400:BAD_STATUS%', 'unknown status refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-999'')::text') like 'ERR:PT400:UNKNOWN_REPORT%', 'unknown report refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-001'', ''NOPE'', ''2026-11-01'', ''2026-11-30'')::text') like 'ERR:PT400:UNKNOWN_ORGANIZATION%', 'unknown organization refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-001'', null, ''2026-11-30'', ''2026-11-01'')::text') like 'ERR:PT400:BAD_DATE_RANGE%', 'end before start refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-001'', null, ''2026-11-01'', null)::text') like 'ERR:PT400:BAD_DATE_RANGE%', 'half a date range refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.report_run_start(''RPT-001'', null, null, null, ''EUR'')::text') like 'ERR:PT400:BAD_CURRENCY%', 'currency other than PHP or USD refused');
select pg_temp.chk(pg_temp.as_user('pending', 'select api.report_run_start(''RPT-001'')::text') like 'ERR:PT403:NOT_ACTIVE%', 'an inactive user cannot start a run');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.report_run_start(''RPT-001'')::text', 'anon') like 'ERR:42501%', 'anon cannot start a run');
select pg_temp.chk(pg_temp.as_user('exec', 'select string_agg(report_code || ''/'' || status || ''/'' || coalesce(run_by_name, ''?'') || ''/'' || coalesce(org_code, ''all''), '','' order by report_code) from api.v_report_runs')
                   = 'RPT-003/ready/Eli Exec/PSG,RPT-009/failed/Ana Admin/all',
                   'the history shows every run with who ran it, the report and the scope');
select pg_temp.chk(pg_temp.as_user('pending', 'select count(*)::text from api.v_report_runs') = '0'
               and pg_temp.as_user('pending', 'select count(*)::text from app.report_run') = '0' and (select count(*) = 2 from app.report_run),
                   'an inactive user sees no history, through the view or the table');
select pg_temp.chk(pg_temp.as_user('exec', 'update app.report_run set status = ''ready'' returning 1') like 'ERR:42501%'
               and pg_temp.as_user('admin', 'delete from app.report_run returning 1') like 'ERR:42501%'
               and pg_temp.as_user('exec', 'insert into app.report_run (report_code) values (''RPT-001'') returning 1') like 'ERR:42501%',
                   'the history cannot be written, edited or deleted directly');

-- ============ 3. CSV export audit entry (FR-28, 23.12) ============
select pg_temp.keep('exp1', to_jsonb(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 120, ''{"source":"warehouse","mode":"rollup","dimensions":["organization","month"],"measures":["net_sales"],"date_from":"2026-01-01","date_to":"2026-11-30","filters":{"organization":["PSG"]},"file_name":"olap-explorer-2026-12-14.csv"}''::jsonb)::text')));
select pg_temp.chk((select a.action = 'export.csv' and a.actor_id = pg_temp.uid('exec') and a.actor_type = 'user' and a.entity = 'olap_explorer'
                       and a.org_key = pg_temp.psg() and a.result = 'success' and (a.details ->> 'row_count')::int = 120
                       and a.details #>> '{filters,organization,0}' = 'PSG' and a.details ->> 'screen' = 'olap_explorer'
                       and a.details ->> 'file_name' = 'olap-explorer-2026-12-14.csv'
                     from audit.audit_log a where a.id::text = (select val #>> '{}' from s where name = 'exp1')),
                   'an export writes who, what, filters and row count; one organization in the filter becomes the organization concerned');
select pg_temp.keep('exp2', to_jsonb(pg_temp.as_user('exec', 'select api.log_export(''ready_report'', 4, ''{"source":"demo","filters":{"organization":["PSG","KPOP"]}}''::jsonb, ''RPT-003'')::text')));
select pg_temp.chk((select a.entity = 'app.report_catalog' and a.entity_id = 'RPT-003' and a.org_key is null and a.details ->> 'source' = 'demo'
                     from audit.audit_log a where a.id::text = (select val #>> '{}' from s where name = 'exp2')),
                   'a report export names the report; two organizations leave the organization empty (all)');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 20001)::text') like 'ERR:PT400:TOO_MANY_ROWS%', 'more than 20,000 rows is refused (23.12)');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 20000)::text') ~ '^[0-9]+$', 'exactly 20,000 rows is allowed');
insert into app.system_settings (setting_key, setting_value) values ('export_row_limit', '100'::jsonb)
  on conflict (setting_key) do update set setting_value = excluded.setting_value;
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 101)::text') like 'ERR:PT400:TOO_MANY_ROWS%'
               and pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 100)::text') ~ '^[0-9]+$',
                   'a lower export row limit in the system settings (FR-39) is applied');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 1, ''{"rows":[["PSG",1]]}''::jsonb)::text') like 'ERR:PT400:BAD_DETAILS%',
                   'only a description of the query is accepted, never the exported rows');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 1, ''{"source":"elsewhere"}''::jsonb)::text') like 'ERR:PT400:BAD_DETAILS%', 'unknown data source refused');
select pg_temp.chk(pg_temp.as_user('exec', format('select api.log_export(''olap_explorer'', 1, %L::jsonb)::text', jsonb_build_object('file_name', repeat('x', 9000)))) like 'ERR:PT400:BAD_DETAILS%',
                   'oversized details refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''ready_report'', 1)::text') like 'ERR:PT400:BAD_SCREEN%'
               and pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', 1, ''{}''::jsonb, ''RPT-001'')::text') like 'ERR:PT400:BAD_SCREEN%'
               and pg_temp.as_user('exec', 'select api.log_export(''settings'', 1)::text') like 'ERR:PT400:BAD_SCREEN%',
                   'screen and report must match');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''ready_report'', 1, ''{}''::jsonb, ''RPT-777'')::text') like 'ERR:PT400:UNKNOWN_REPORT%', 'unknown report refused');
select pg_temp.chk(pg_temp.as_user('exec', 'select api.log_export(''olap_explorer'', -1)::text') like 'ERR:PT400:BAD_ROW_COUNT%', 'negative row count refused');
select pg_temp.chk(pg_temp.as_user('pending', 'select api.log_export(''olap_explorer'', 1)::text') like 'ERR:PT403:NOT_ACTIVE%', 'an inactive user cannot export');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.log_export(''olap_explorer'', 1)::text', 'anon') like 'ERR:42501%', 'anon cannot call the export log');
select pg_temp.chk(pg_temp.as_user('exec', 'select count(*)::text from api.v_audit_log') = '0'
               and pg_temp.as_user('admin', 'select count(*)::text from api.v_audit_log where action = ''export.csv''') = '4',
                   'the export entries are visible to the Super Admin only (migration 20)');
select pg_temp.chk(pg_temp.as_user('exec', 'select audit.write_event(''export.csv'')::text') like 'ERR:42501%', 'the browser still cannot write the audit log directly');

-- ============ 4. Stock coverage (4.5.1, 20.9) ============
-- PSG at 2026-12-01: on hand 7 + 0 + 2 = 9; sold in the 30 days to 2026-12-01: 4 (P-1) + 1 (P-2) = 5 -> 9 / (5 / 30) = 54.0 days.
-- KPOP at 2026-11-25: 3 on hand, 1 sold -> 90.0 days. Company: 12 / (6 / 30) = 60.0 (sum over sum, 21.6; not the average 72).
select pg_temp.keep('sc_org', pg_temp.sc('exec', 'organization')::jsonb);
select pg_temp.chk((select val #>> '{rows,1,organization}' = 'PSG' and (val #>> '{rows,1,on_hand}')::int = 9 and (val #>> '{rows,1,units_sold_30d}')::int = 5
                       and (val #>> '{rows,1,days_of_inventory}')::numeric = 54.0 and (val #>> '{rows,1,products}')::int = 3
                       and (val #>> '{rows,1,out_of_stock}')::int = 1 and (val #>> '{rows,1,low_stock}')::int = 1
                       and val #>> '{rows,1,snapshot_date}' = '2026-12-01' from s where name = 'sc_org'),
                   'PSG: 3 products, 9 on hand, 5 sold in 30 days -> 54.0 days; 1 out of stock, 1 low');
select pg_temp.chk((select (val #>> '{rows,0,days_of_inventory}')::numeric = 90.0 and val #>> '{rows,0,snapshot_date}' = '2026-11-25' from s where name = 'sc_org'),
                   'KPOP: 3 on hand, 1 sold -> 90.0 days, at its own snapshot date');
select pg_temp.chk((select (val #>> '{total,on_hand}')::int = 12 and (val #>> '{total,days_of_inventory}')::numeric = 60.0
                       and val #>> '{total,first_snapshot_date}' = '2026-11-25' and val #>> '{total,last_snapshot_date}' = '2026-12-01'
                     from s where name = 'sc_org'),
                   'company total 12 on hand, 60.0 days (sum over sum, never the average of 54 and 90)');
select pg_temp.chk((select (val #>> '{rows,1,on_hand}')::int <> 99 + 9 from s where name = 'sc_org'),
                   'an older snapshot is never added (inventory is semi-additive across dates)');
select pg_temp.keep('sc_prod', pg_temp.sc('exec', 'product', '{"organization":["PSG"]}')::jsonb);
select pg_temp.chk((select jsonb_array_length(val -> 'rows') = 3 and (val #>> '{total,on_hand}')::int = 9 from s where name = 'sc_prod'),
                   'drill to products of PSG: 3 rows, the total matches the PSG row');
select pg_temp.chk((select r ->> 'days_of_inventory' is null and (r ->> 'units_sold_30d')::int = 0 and r ->> 'product' = 'Court Pro'
                     from s, jsonb_array_elements(val -> 'rows') r where name = 'sc_prod' and r ->> 'product' = 'Court Pro'),
                   'a product with no sales in 30 days has no days of inventory (empty, never 0 or infinite)');
select pg_temp.chk((select (r ->> 'days_of_inventory')::numeric = 0.0 and (r ->> 'out_of_stock')::int = 1
                     from s, jsonb_array_elements(val -> 'rows') r where name = 'sc_prod' and r ->> 'product' = 'Mystery ball'),
                   'an out-of-stock product that sold has 0.0 days');
select pg_temp.chk((select (r ->> 'days_of_inventory')::numeric = 52.5 from s, jsonb_array_elements(val -> 'rows') r where name = 'sc_prod' and r ->> 'product' = 'Runner X'),
                   'product level equals v_inventory_current (Runner X 52.5 days)');
select pg_temp.chk((select (val ->> 'row_count')::int = 2 and val ->> 'level' = 'category' from (select pg_temp.sc('exec', 'category')::jsonb as val) x),
                   'category level keeps organizations apart (each has its own snapshot date)');
select pg_temp.chk((select (val ->> 'row_count')::int = 1 and val #>> '{rows,0,category}' = 'Unmapped' and (val #>> '{rows,0,products}')::int = 3
                     from (select pg_temp.sc('exec', 'category', '{"organization":["PSG"],"category":["Unmapped"]}')::jsonb as val) x),
                   'slice organization and category: PSG products with no category mapping are under Unmapped');
select pg_temp.chk((select (val ->> 'row_count')::int = 0 and (val #>> '{total,products}')::int = 0 and val #> '{total,days_of_inventory}' = 'null'::jsonb
                     from (select pg_temp.sc('exec', 'product', '{"category":["Nope"]}')::jsonb as val) x),
                   'a slice with no stock returns no rows and an empty total');
select pg_temp.chk((select (val ->> 'row_count')::int = 1 and val ->> 'truncated' = 'true' from (select pg_temp.sc('exec', 'product', '{}', 1)::jsonb as val) x),
                   'the row limit is enforced and reported');
select pg_temp.chk(pg_temp.sc('exec', 'brand') like 'ERR:PT400:BAD_LEVEL%', 'unknown level refused');
select pg_temp.chk(pg_temp.sc('exec', 'product', '{"org_code = org_code or 1=1 --":["x"]}') like 'ERR:PT400:UNKNOWN_FILTER_DIMENSION%', 'a hostile filter key is refused');
select pg_temp.chk(pg_temp.sc('exec', 'product', '{"organization":[]}') like 'ERR:PT400:BAD_FILTER_VALUES%', 'an empty filter list is refused');
select pg_temp.chk(pg_temp.sc('exec', 'product', '{}', 0) like 'ERR:PT400:BAD_LIMIT%', 'a zero limit is refused');
select pg_temp.chk(pg_temp.sc('pending', 'organization') like 'ERR:PT403:NOT_ACTIVE%', 'an inactive user cannot read stock coverage');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.stock_coverage(''organization'')::text', 'anon') like 'ERR:42501%', 'anon cannot read stock coverage');
select pg_temp.chk((select prosecdef = false from pg_proc where oid = 'api.stock_coverage(text,jsonb,int)'::regprocedure),
                   'stock coverage runs with the caller''s rights (RLS applies)');
select pg_temp.chk((select count(*) = 3 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                     where n.nspname = 'api' and p.proname in ('log_export','report_run_start','report_run_finish') and p.prosecdef
                       and array_to_string(p.proconfig, ',') like '%search_path=""%'),
                   'the three writing functions are SECURITY DEFINER with a pinned empty search_path');
select pg_temp.chk((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'app' and c.relkind in ('r','p') and not c.relrowsecurity), 'every app table has RLS enabled');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M34_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
