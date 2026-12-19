-- LIVE variant (generated from m35_store_push.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 35 acceptance tests: a store pushes its changed records (api.receive_store_push), they load through the
-- normal contract path, the daily summaries refresh, and open pages are told which store and entities changed.
-- One transaction, ALWAYS rolled back.
create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
grant all on t_results to anon;

-- Runs the receiver exactly as PostgREST would for the store: role anon. Returns the JSON answer or ERR:<sqlstate>.
create function pg_temp.push(p_payload text, p_sig text) returns text language plpgsql as $$
declare v text;
begin
  begin
    set local role anon;
    select api.receive_store_push(p_payload, p_sig)::text into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  return v;
end $$;
grant execute on function pg_temp.push(text, text) to anon;
create function pg_temp.sign(p_payload text, p_secret text, p_t bigint default null) returns text language sql as $$
  select 't=' || coalesce(p_t, floor(extract(epoch from now()))::bigint) || ',v1='
         || encode(extensions.hmac(convert_to(coalesce(p_t, floor(extract(epoch from now()))::bigint)::text || '.' || p_payload, 'UTF8'),
                                   convert_to(p_secret, 'UTF8'), 'sha256'), 'hex') $$;

-- Contract records as ZPU's own gateway serves them
create function pg_temp.product(id text, upd text) returns jsonb language sql as $$
  select jsonb_build_object('source_product_id', id, 'sku', 'ZPU-' || id, 'product_name', 'ZAVENTRA Case C' || id, 'category', 'Cases',
    'subcategory', null, 'brand', 'ZAVENTRA', 'list_price', '2232.14', 'unit_cost', '1785.71', 'cost_basis', 'standard',
    'is_active', true, 'currency_code', 'PHP', 'source_updated_at', upd, 'is_deleted', false, 'data_label', 'real') $$;
create function pg_temp.stock(id text, qty int, upd text) returns jsonb language sql as $$
  select jsonb_build_object('snapshot_date', '2026-12-19', 'source_product_id', id, 'quantity_on_hand', qty, 'quantity_reserved', null,
    'reorder_level', 5, 'unit_cost', '1785.71', 'cost_basis', 'standard', 'currency_code', 'PHP', 'source_updated_at', upd,
    'data_label', 'real') $$;
create function pg_temp.line(order_no text, upd text) returns jsonb language sql as $$
  select jsonb_build_object('source_order_id', order_no, 'source_order_line_id', order_no || '1', 'line_no', 1,
    'order_ts', '2026-12-19T00:52:00.000Z', 'order_status', 'Completed', 'source_status', 'Completed', 'source_product_id', '1181',
    'quantity', 2, 'unit_price', '2232.14', 'discount_amount', '0.00', 'tax_amount', '535.72', 'shipping_fee', '0.00',
    'unit_cost', '1785.71', 'cost_basis', 'standard', 'discount_basis', 'tracked', 'product_identity', 'known', 'currency_code', 'PHP',
    'channel_type', 'Online', 'payment_method', 'GCash', 'is_deleted', false, 'source_updated_at', upd, 'data_label', 'real') $$;
create function pg_temp.total(d text, lines int, net text, upd text) returns jsonb language sql as $$
  select jsonb_build_object('control_date', d, 'order_lines', lines, 'net_sales', net, 'sample_order_lines', 0,
    'sample_net_sales', '0.00', 'data_label', 'real', 'currency_code', 'PHP', 'source_updated_at', upd) $$;
create function pg_temp.payload(org text, entities jsonb) returns text language sql as $$
  select jsonb_build_object('org', org, 'contract_version', '1.3', 'sent_at', '2026-12-19T00:52:25.000Z', 'entities', entities)::text $$;

create temp table k (name text primary key, v text);
insert into k values ('secret', 'zpu-push-secret-for-tests-0123456789abcdefgh');

-- ============ 1. Who may call it ============
select pg_temp.chk(has_function_privilege('anon', 'api.receive_store_push(text,text)', 'execute')
                   and not has_function_privilege('authenticated', 'api.receive_store_push(text,text)', 'execute'),
                   'only anon (the store, with the publishable key) may call api.receive_store_push');
select pg_temp.chk((select array_agg(n.nspname || '.' || p.proname) = array['api.receive_store_push'] from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                     where n.nspname in ('app','org','audit','api','integration','core','reporting') and has_function_privilege('anon', p.oid, 'execute')),
                   'anon can execute nothing else in the owned schemas');
select pg_temp.chk(not has_table_privilege('anon', 'integration.store_push', 'select') and not has_table_privilege('anon', 'integration.store_push_inbox', 'select')
                   and (select count(*) = 3 from pg_policies where schemaname = 'integration' and tablename like 'store_push%' and qual like '%super_admin%'),
                   'anon cannot read the push tables; signed-in users see their rows only as a Super Admin (no secrets are kept there)');

-- ============ 2. Off until a store is enabled with a secret ============
create temp table p1 as select pg_temp.payload('ZPU', jsonb_build_object('inventory_snapshots', jsonb_build_array(pg_temp.stock('1181', 8, '2026-12-19T00:52:24.250Z')))) as body;
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), (select v from k where name = 'secret'))) like 'ERR:PT401:%',
                   'no store_push row: refused as unauthorized');
insert into integration.store_push (org_key, enabled) select org_key, false from org.organization where org_code = 'ZPU';
select vault.create_secret((select v from k where name = 'secret'), 'store_push_secret_ZPU');
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), (select v from k where name = 'secret'))) like 'ERR:PT401:%',
                   'store_push row present but enabled = false: refused');
update integration.store_push set enabled = true;
update vault.secrets set secret = 'short' where name = 'store_push_secret_ZPU';
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), 'short')) like 'ERR:PT401:%',
                   'a Vault secret shorter than 32 characters counts as no secret');
update vault.secrets set secret = (select v from k where name = 'secret') where name = 'store_push_secret_ZPU';

-- ============ 3. A real push loads at once ============
create temp table p2 as select pg_temp.payload('ZPU', jsonb_build_object(
  'products', jsonb_build_array(pg_temp.product('1181', '2026-12-19T00:52:24.250Z')),
  'inventory_snapshots', jsonb_build_array(pg_temp.stock('1181', 8, '2026-12-19T00:52:24.250Z')),
  'order_lines', jsonb_build_array(pg_temp.line('1017', '2026-12-19T00:52:24.250Z')),
  'control_totals', jsonb_build_array(pg_temp.total('2026-12-19', 1, '4464.28', '2026-12-19T00:52:24.250Z')))) as body;
create temp table sg as select pg_temp.sign((select body from p2), (select v from k where name = 'secret')) as v;
create temp table a2 as select pg_temp.push((select body from p2), (select v from sg)) as res;
select pg_temp.chk((select res::jsonb #>> '{results,products}' = 'loaded' and res::jsonb #>> '{results,inventory_snapshots}' = 'loaded'
                      and res::jsonb #>> '{results,order_lines}' = 'loaded' and res::jsonb #>> '{results,control_totals}' = 'loaded' from a2),
                   'a signed push loads products, stock, the order line and the day''s control total');
select pg_temp.chk((select quantity_on_hand = 8 from api.v_inventory_current where org_code = 'ZPU' and source_product_id = '1181'),
                   'the stock list (api.v_inventory_current) shows the new quantity straight away');
select pg_temp.chk((select count(*) = 1 from core.fact_sales_line f join org.organization o using (org_key)
                     where o.org_code = 'ZPU' and f.source_order_id = '1017'), 'the order line is in the sales facts');
select pg_temp.chk((select net_sales_php > 0 from api.v_daily_kpis where org_code = 'ZPU' and full_date = '2026-12-19'),
                   'the daily totals (api.v_daily_kpis) include the order right away');
select pg_temp.chk((select count(*) = 4 and bool_and(run_type = 'push' and status = 'succeeded') from integration.sync_batch b
                     join org.organization o using (org_key) where o.org_code = 'ZPU'), 'four batches, run type push, all succeeded');
select pg_temp.chk((select count(*) = 0 from integration.sync_watermark w join org.source_system s using (source_system_key)
                     join org.organization o using (org_key) where o.org_code = 'ZPU'),
                   'a push does not move the scan watermark (the hourly chain still reads everything)');
select pg_temp.chk((select count(*) = 1 from realtime.messages where topic = 'omnispace:data' and event = 'data_changed' and private), 'one broadcast on the private channel omnispace:data');
select pg_temp.chk((select payload ->> 'org' = 'ZPU' and payload -> 'entities' = '["control_totals","inventory_snapshots","order_lines","products"]'::jsonb
                      and (select count(*) from jsonb_object_keys(payload)) = 3 from realtime.messages order by id desc limit 1),
                   'the broadcast names the store and entities only (no records)');

-- ============ 4. Refusals ============
select pg_temp.chk(pg_temp.push((select body from p2), (select v from sg)) like 'ERR:PT409:%', 'the same signed push sent twice: the second is refused (replay)');
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), (select v from k where name = 'secret'), floor(extract(epoch from now()))::bigint - 301)) like 'ERR:PT401:%',
                   'signed 5 minutes and 1 second ago: refused');
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), (select v from k where name = 'secret'), floor(extract(epoch from now()))::bigint + 301)) like 'ERR:PT401:%',
                   'dated 5 minutes ahead: refused');
select pg_temp.chk(pg_temp.push(replace((select body from p1), '8,', '80,'), pg_temp.sign((select body from p1), (select v from k where name = 'secret'), floor(extract(epoch from now()))::bigint - 2)) like 'ERR:PT401:%',
                   'a payload changed after signing: refused');
select pg_temp.chk(pg_temp.push((select body from p1), pg_temp.sign((select body from p1), 'another-secret-of-enough-length-000000000', floor(extract(epoch from now()))::bigint - 3)) like 'ERR:PT401:%',
                   'signed with another secret: refused');
insert into integration.store_push (org_key, enabled) select org_key, true from org.organization where org_code = 'KPOP';
select vault.create_secret('kpop-push-secret-for-tests-0123456789abcdefgh', 'store_push_secret_KPOP');
create temp table pk as select pg_temp.payload('KPOP', jsonb_build_object('products', '[]'::jsonb)) as body;
select pg_temp.chk(pg_temp.push((select body from pk), pg_temp.sign((select body from pk), (select v from k where name = 'secret'))) like 'ERR:PT401:%',
                   'ZPU''s secret cannot push for another store');
select pg_temp.chk(pg_temp.push((select body from p1), 'v1=abc') like 'ERR:PT401:%' and pg_temp.push('not json', pg_temp.sign('not json', (select v from k where name = 'secret'))) like 'ERR:PT401:%',
                   'a malformed signature or a payload that is not JSON: refused');
select pg_temp.chk(pg_temp.push(repeat('x', 4000001), 't=1,v1=0') like 'ERR:PT413:%', 'a payload over 4 MB: refused before any work');
create temp table p3 as select pg_temp.payload('ZPU', jsonb_build_object('customers', '[]'::jsonb)) as body;
select pg_temp.chk(pg_temp.push((select body from p3), pg_temp.sign((select body from p3), (select v from k where name = 'secret'))) like 'ERR:PT400:%',
                   'an entity outside the contract: refused');
create temp table p4 as select replace(pg_temp.payload('ZPU', '{}'::jsonb), '"1.3"', '"1.2"') as body;
select pg_temp.chk(pg_temp.push((select body from p4), pg_temp.sign((select body from p4), (select v from k where name = 'secret'))) like 'ERR:PT400:%',
                   'another contract version: refused');
update integration.store_push set max_records = 1 where org_key = (select org_key from org.organization where org_code = 'ZPU');
create temp table p5 as select pg_temp.payload('ZPU', jsonb_build_object('inventory_snapshots', jsonb_build_array(pg_temp.stock('1181', 7, '2026-12-19T00:53:00.000Z'), pg_temp.stock('1182', 7, '2026-12-19T00:53:00.000Z')))) as body;
select pg_temp.chk(pg_temp.push((select body from p5), pg_temp.sign((select body from p5), (select v from k where name = 'secret'))) like 'ERR:PT413:%',
                   'more records than max_records: refused (the hourly chain carries them)');
update integration.store_push set max_records = 1000;
select pg_temp.chk((select count(*) = 0 from integration.sync_batch b join org.organization o using (org_key) where o.org_code = 'KPOP'),
                   'refused pushes load nothing');

-- ============ 5. Newer wins, older is ignored, bad records are quarantined ============
create temp table p6 as select pg_temp.payload('ZPU', jsonb_build_object('inventory_snapshots', jsonb_build_array(pg_temp.stock('1181', 30, '2026-12-19T00:40:00.000Z')))) as body;
select pg_temp.push((select body from p6), pg_temp.sign((select body from p6), (select v from k where name = 'secret')));
select pg_temp.chk((select quantity_on_hand = 8 from api.v_inventory_current where org_code = 'ZPU' and source_product_id = '1181'),
                   'an older version arriving late does not overwrite the newer stock (newer wins)');
create temp table p7 as select pg_temp.payload('ZPU', jsonb_build_object('inventory_snapshots', jsonb_build_array(
  pg_temp.stock('1181', 6, '2026-12-19T00:55:00.000Z'), pg_temp.stock('1181', 5, '2026-12-19T00:55:00.000Z') - 'currency_code' || '{"source_product_id":"1183"}'::jsonb))) as body;
create temp table a7 as select pg_temp.push((select body from p7), pg_temp.sign((select body from p7), (select v from k where name = 'secret'))) as res;
select pg_temp.chk((select quantity_on_hand = 6 from api.v_inventory_current where org_code = 'ZPU' and source_product_id = '1181'),
                   'a newer version replaces the stock');
select pg_temp.chk((select res::jsonb #>> '{results,inventory_snapshots}' = 'partial' from a7)
                   and (select count(*) = 1 from integration.quarantine_record q join org.organization o using (org_key) where o.org_code = 'ZPU'),
                   'a record that breaks the contract is quarantined with its reasons; the good one still loads');

-- ============ 6. While the hourly copy is loading the same entity, records wait and load with the next push ============
create temp table hb as select integration.open_batch(o.org_key, s.source_system_key, 'inventory_snapshots', 'incremental', '2026-12-01', null, '2026-12-19')
  as id from org.organization o join org.source_system s using (org_key) where o.org_code = 'ZPU';
create temp table p8 as select pg_temp.payload('ZPU', jsonb_build_object('inventory_snapshots', jsonb_build_array(pg_temp.stock('1181', 4, '2026-12-19T00:56:00.000Z')))) as body;
create temp table a8 as select pg_temp.push((select body from p8), pg_temp.sign((select body from p8), (select v from k where name = 'secret'))) as res;
select pg_temp.chk((select res::jsonb #>> '{results,inventory_snapshots}' = 'deferred' from a8) and (select count(*) = 1 from integration.store_push_inbox),
                   'a running load of the same entity: the push waits in the inbox (no clash with the hourly copy)');
select integration.finish_batch((select id from hb), null, true);
create temp table p9 as select pg_temp.payload('ZPU', jsonb_build_object('products', jsonb_build_array(pg_temp.product('1181', '2026-12-19T00:57:00.000Z')))) as body;
select pg_temp.push((select body from p9), pg_temp.sign((select body from p9), (select v from k where name = 'secret')));
select pg_temp.chk((select quantity_on_hand = 4 from api.v_inventory_current where org_code = 'ZPU' and source_product_id = '1181')
                   and (select count(*) = 0 from integration.store_push_inbox), 'the next push loads the waiting records first and empties the inbox');

-- ============ 7. Rate limit and the change channel policy ============
update integration.store_push set max_per_minute = 1 where org_key = (select org_key from org.organization where org_code = 'ZPU');
create temp table p10 as select pg_temp.payload('ZPU', jsonb_build_object('products', '[]'::jsonb)) as body;
select pg_temp.chk(pg_temp.push((select body from p10), pg_temp.sign((select body from p10), (select v from k where name = 'secret'))) like 'ERR:PT429:%',
                   'over max_per_minute: refused');
select pg_temp.chk((select count(*) = 1 from pg_policies where schemaname = 'realtime' and tablename = 'messages' and policyname = 'omnispace_data_listen'
                      and roles = '{authenticated}' and qual like '%omnispace:data%' and qual like '%is_active%'),
                   'only active signed-in users may join the change channel');
select pg_temp.chk((select count(*) >= 1 from audit.audit_log where action = 'migration.store_realtime_push'), 'the migration is recorded in the audit log');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M35_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
