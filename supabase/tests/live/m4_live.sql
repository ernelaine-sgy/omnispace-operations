-- LIVE variant (generated from m4_warehouse.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 4 acceptance tests: warehouse dimensions, facts, the loader (validation, corrections, tombstones,
-- quarantine, idempotent replay), reconciliation, retention and who may read what. One transaction, ALWAYS rolled back.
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
insert into k values ('admin','cccccccc-0000-0000-0000-000000000001'), ('exec','cccccccc-0000-0000-0000-000000000002'),
                     ('pending','cccccccc-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m4.test' from k where name in ('admin','exec','pending');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true where id = pg_temp.uid('exec');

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

-- ============ 1. Structure ============
select pg_temp.chk((select count(*) = max(full_date) - min(full_date) + 1 and min(full_date) in ('2024-01-01', '2023-01-01')
                           and max(full_date) = '2028-12-31' from core.dim_date),
                   'dim_date covers every day from 2024-01-01 (2023-01-01 from migration 33) to 2028-12-31');
select pg_temp.chk((select is_weekend and day_of_week = 6 and year_quarter = '2026-Q4' and iso_week = 50 from core.dim_date where date_key = 20261212),
                   'dim_date attributes are right (2026-12-12 is a Saturday, ISO week 50, 2026-Q4)');
select pg_temp.chk((select array_agg(status_name order by status_key) = array['Pending','Processing','Completed','Cancelled'] from core.dim_order_status),
                   'four order statuses, Processing included (contract v1.3)');
select pg_temp.chk((select count(*) = 3 from org.organization o
                     where exists (select 1 from core.dim_customer c where c.org_key = o.org_key and c.is_unknown_member)
                       and exists (select 1 from core.dim_category c join core.dim_department d using (department_key)
                                   where c.org_key = o.org_key and c.category_name = 'Unmapped' and d.department_name = 'Unmapped')),
                   'every organization has an Unknown customer and an Unmapped category (no empty fact keys)');
select pg_temp.chk((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'core' and c.relkind in ('r','p') and not c.relrowsecurity), 'every core table has RLS enabled');
-- Approved exception (owner's decision, 20 Dec 2026): migration 54 lets the worker write the four Contract v1.4 tables
-- directly, because loader/sync_v14.py loads them without a database function. Every other core table stays owner-only.
-- To remove the exception later, load v1.4 through a SECURITY DEFINER function and revoke the worker's writes.
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants where grantee in ('anon','authenticated','omnispace_worker')
                     and table_schema = 'core' and privilege_type <> 'SELECT'
                     and not (grantee = 'omnispace_worker'
                              and table_name in ('dim_product_variant','fact_purchase_receipts','fact_inventory_movements','dim_promotion'))),
                   'nobody but the owner can write core tables directly (except the worker on the four v1.4 tables)');
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants where grantee in ('anon','authenticated')
                     and table_schema = 'core' and table_name in ('dim_product_variant','fact_purchase_receipts','fact_inventory_movements','dim_promotion')
                     and privilege_type <> 'SELECT'), 'signed-in users cannot write the v1.4 tables');
select pg_temp.chk(has_function_privilege('omnispace_worker', 'integration.load_page(uuid,jsonb)', 'execute')
               and not has_function_privilege('authenticated', 'integration.load_page(uuid,jsonb)', 'execute')
               and not has_function_privilege('anon', 'integration.load_page(uuid,jsonb)', 'execute'),
                   'only the worker can run the loader');
select pg_temp.chk((select count(*) = 6 from pg_constraint where contype in ('u','p')
                     and conrelid::regclass::text like 'core.fact_%'
                     and conname in ('fact_sales_line_grain','fact_sales_line_line_id','fact_returns_grain','fact_expenses_grain',
                                     'fact_inventory_snapshot_pkey','fact_targets_pkey')),
                   'every fact grain key from 22.4 is enforced by a unique constraint');
select pg_temp.chk((select count(*) = 0 from information_schema.columns where table_schema = 'core' and table_name = 'dim_customer'
                     and column_name ~ '(name|email|phone|address)' and column_name <> 'display_name_masked')
               -- migration 62's store-masked name (E******** S*) is the one allowed name column, and only with its form check
               and (not exists (select 1 from information_schema.columns where table_schema = 'core' and table_name = 'dim_customer'
                                 and column_name = 'display_name_masked')
                    or exists (select 1 from pg_constraint where conname = 'dim_customer_display_name_masked_form')),
                   'customer dimension has no personal-data columns (only a store-masked name, form-checked)');

-- ============ 2. Products, categories, placeholders ============
insert into core.dim_category (org_key, department_key, category_name)
  select pg_temp.k('psg')::smallint, department_key, 'Footwear' from core.dim_department where department_name = 'Sports';
insert into core.category_map (org_key, source_category, category_key)
  select pg_temp.k('psg')::smallint, 'Shoes', category_key from core.dim_category where category_name = 'Footwear';
insert into s values ('b_prod', to_jsonb(pg_temp.batch('psg', 'products')));
select pg_temp.keep('r_prod', pg_temp.load((select val #>> '{}' from s where name = 'b_prod')::uuid, pg_temp.page('products', jsonb_build_array(
  jsonb_build_object('source_product_id','P-1','sku','SKU1','product_name','Runner X','category','Shoes','subcategory','Running',
    'brand','Fleet','list_price','500.00','unit_cost','300.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-2','product_name','Mystery ball','category','Balls','subcategory',null,
    'brand',null,'list_price','100.00','unit_cost',null,'cost_basis','not_tracked','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-3','product_name','Bad cost','list_price','100.00','unit_cost',null,
    'cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z')))));
select pg_temp.chk((select val = '{"entity":"products","received":3,"loaded":2,"unchanged":0,"deleted":0,"rejected":1}'::jsonb from s where name = 'r_prod'),
                   'product page: 2 loaded, 1 rejected (COST_BASIS_MISMATCH), valid rows still load');
select pg_temp.chk((select d.department_name = 'Sports' and c.category_name = 'Footwear' and sc.subcategory_name = 'Running' and b.brand_name = 'Fleet'
                     from core.dim_product p join core.dim_subcategory sc using (subcategory_key) join core.dim_category c using (category_key)
                     join core.dim_department d using (department_key) join core.dim_brand b using (brand_key)
                     where p.source_product_id = 'P-1'), 'mapped category rolls up to its department (Shoes -> Footwear -> Sports)');
select pg_temp.chk((select c.category_name = 'Unmapped' and sc.subcategory_name = 'Unknown' and b.brand_name = 'Unknown' and p.source_category = 'Balls'
                     from core.dim_product p join core.dim_subcategory sc using (subcategory_key) join core.dim_category c using (category_key)
                     join core.dim_brand b using (brand_key) where p.source_product_id = 'P-2'),
                   'unmapped category loads under Unmapped (label kept for remapping), missing brand -> Unknown');
select pg_temp.chk((select reasons = '["COST_BASIS_MISMATCH"]'::jsonb from integration.quarantine_record where source_record_key = 'P-3'),
                   'cost_basis standard with no cost is quarantined, never set to 0');
select pg_temp.chk(pg_temp.finish((select val #>> '{}' from s where name = 'b_prod')::uuid) = 'partial', 'batch with a rejected row closes as partial');

-- ============ 3. Order lines ============
insert into s values ('b_ol', to_jsonb(pg_temp.batch('psg', 'order_lines')));
create function pg_temp.bol() returns uuid language sql as $$ select (val #>> '{}')::uuid from s where name = 'b_ol' $$;
select pg_temp.keep('r_ol', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1),
  pg_temp.ol('L2', 'O1', 2, '{"source_product_id":"P-2","unit_cost":null,"cost_basis":"not_tracked","channel_type":null,"customer_ref":null,"city":null,"province":null,"region":null,"payment_method":null,"discount_amount":"0.00"}'),
  pg_temp.ol('L3', 'O2', 1, '{"source_product_id":"P-NEW","channel_type":"Online","order_ts":"2026-12-01T17:00:00.000Z","source_updated_at":"2026-12-01T17:00:00.000Z"}'),
  pg_temp.ol('L4', 'O3', 1, '{"unit_cost":null}'),
  pg_temp.ol('L5', 'O3', 2, '{"discount_amount":"1000.01"}'),
  pg_temp.ol('L6', 'O3', 3, '{"unit_price":"5.5"}'),
  pg_temp.ol('L7', 'O3', 4, '{"organization_code":"KPOP"}'),
  pg_temp.ol('L8', 'O4', 1, '{"order_ts":"2022-06-01T00:00:00.000Z","source_updated_at":"2022-06-01T00:00:00.000Z"}'),
  pg_temp.ol('L9', 'O4', 2, '{"order_ts":"2027-12-01T00:00:00.000Z"}'),
  pg_temp.ol('L10','O5', 1, '{"currency_code":"USD"}'),
  pg_temp.ol('L11','O1', 1),
  pg_temp.ol('L12','O6', 1, '{"order_status":"Shipped"}'),
  pg_temp.ol('L13','O7', 1, '{"order_status":"Pending"}')))));
select pg_temp.chk((select val = '{"entity":"order_lines","received":13,"loaded":4,"unchanged":0,"deleted":0,"rejected":9}'::jsonb from s where name = 'r_ol'),
                   'order-line page: 4 loaded, 9 rejected, nothing silently dropped');
select pg_temp.chk((select array_agg(source_record_key || '=' || (reasons ->> 0) order by source_record_key) =
                      array['L10=FX_RATE_MISSING','L11=KEY_CONFLICT','L12=BAD_ORDER_STATUS','L4=COST_BASIS_MISMATCH','L5=NEGATIVE_NET',
                            'L6=BAD_UNIT_PRICE','L7=ORG_MISMATCH','L8=DATE_OUT_OF_RANGE','L9=FUTURE_DATE']
                     from integration.quarantine_record where batch_id = pg_temp.bol()),
                   'each rejected line is quarantined with the right reason');
select pg_temp.chk((select gross_amount = 1000 and discount_amount = 100 and net_sales = 900 and total_amount = 900
                       and cogs = 600 and gross_profit = 300 and net_sales_php = 900 and gross_profit_php = 300 and fx_rate_to_php = 1
                     from pg_temp.line('L1')), 'arithmetic: gross 1000, net 900, cogs 600, gross profit 300 (generated, PHP rate 1)');
select pg_temp.chk((select unit_cost is null and cogs is null and gross_profit is null and cogs_php is null and net_sales = 1000 and cost_basis = 'not_tracked'
                     from pg_temp.line('L2')), 'cost not tracked: sale loads, COGS and gross profit NULL (never 0) (D22)');
select pg_temp.chk((select ch.channel_type = 'Unmapped' and cu.is_unknown_member and ci.city_name = 'Unknown' and pm.method_name = 'Unknown'
                     from pg_temp.line('L2') l join core.dim_channel ch using (channel_key) join core.dim_customer cu using (customer_key)
                     join core.dim_city ci using (city_key) join core.dim_payment_method pm using (payment_method_key)),
                   'missing channel, customer, city and payment method land on Unmapped/Unknown members');
select pg_temp.chk((select ch.channel_type = 'Walk-in' and ch.platform = 'Store' and ci.city_name = 'Bacolod City' and pv.province_name = 'Negros Occidental'
                       and r.region_name = 'Western Visayas' and pm.method_name = 'GCash' and pt.type_name = 'Unknown'
                     from pg_temp.line('L1') l join core.dim_channel ch using (channel_key) join core.dim_city ci using (city_key)
                     join core.dim_province pv using (province_key) join core.dim_region r using (region_key)
                     join core.dim_payment_method pm using (payment_method_key) join core.dim_payment_type pt using (payment_type_key)),
                   'location snowflake built from the line; new payment method waits under type Unknown for classification');
select pg_temp.chk((select l.date_key = 20261202 and ch.platform = 'Website' and p.is_placeholder and not p.is_active
                     from pg_temp.line('L3') l join core.dim_channel ch using (channel_key) join core.dim_product p using (product_key)),
                   'Manila date (17:00Z -> next day), Online defaults to Website, unknown product becomes a placeholder');
select pg_temp.chk((select first_order_date = '2026-11-20' from core.dim_customer where source_customer_id = 'CUST-1'),
                   'customer first completed order date recorded');
select pg_temp.chk((select records_received = 13 and records_accepted = 4 and records_rejected = 9 from integration.sync_batch where batch_id = pg_temp.bol()),
                   'batch counters: received = accepted + rejected');
select pg_temp.chk((select count(*) = 13 and count(*) filter (where status = 'rejected' and reject_reasons is not null) = 9
                     from integration.raw_record where batch_id = pg_temp.bol()), 'every received record is in raw_record with its outcome');

-- replay the same page: no duplicates, nothing changes
select pg_temp.keep('cnt_before', (select to_jsonb(count(*)) from core.fact_sales_line));
select pg_temp.keep('r_ol2', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(pg_temp.ol('L1', 'O1', 1)))));
select pg_temp.chk((select count(*) = 4 from core.fact_sales_line) and (select net_sales = 900 from pg_temp.line('L1')),
                   'replaying a line creates no duplicate (idempotent)');
-- an OLDER version is ignored; a NEWER one replaces
select pg_temp.keep('r_old', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1, '{"quantity":9,"source_updated_at":"2026-11-19T00:00:00.000Z"}')))));
select pg_temp.chk((select val ->> 'unchanged' = '1' from s where name = 'r_old') and (select quantity = 2 from pg_temp.line('L1')),
                   'an older version of a line is ignored (correction rule by source_updated_at)');
select pg_temp.keep('r_new', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1, '{"quantity":3,"source_updated_at":"2026-11-21T00:00:00.000Z"}')))));
select pg_temp.chk((select quantity = 3 and net_sales = 1400 from pg_temp.line('L1')), 'a newer version replaces the stored line (correction)');
-- tombstone
select pg_temp.keep('r_del', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  jsonb_build_object('source_order_id','O2','source_order_line_id','L3','line_no',1,'is_deleted',true,'source_updated_at','2026-12-05T00:00:00.000Z')))));
select pg_temp.chk((select val ->> 'deleted' = '1' from s where name = 'r_del') and not exists (select 1 from pg_temp.line('L3') where sales_line_key is not null),
                   'a tombstone removes the line');
-- require_unit_cost = true restores System Documentation 22.13
update app.system_settings set setting_value = 'true' where setting_key = 'require_unit_cost';
select pg_temp.keep('r_req', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  pg_temp.ol('L20', 'O20', 1, '{"unit_cost":null,"cost_basis":"not_tracked"}')))));
select pg_temp.chk((select reasons = '["COST_REQUIRED"]'::jsonb from integration.quarantine_record where source_record_key = 'L20'),
                   'with require_unit_cost = true, a line without cost is quarantined (22.13 rule)');
update app.system_settings set setting_value = 'false' where setting_key = 'require_unit_cost';
-- FX: once a USD rate exists, the USD line loads, converted with the latest earlier rate
insert into core.fx_rate (rate_date, currency_code, php_per_unit, source) values ('2026-11-15', 'USD', 56.250000, 'manual');
select pg_temp.keep('r_usd', pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', jsonb_build_array(
  pg_temp.ol('L10', 'O5', 1, '{"currency_code":"USD","source_updated_at":"2026-11-22T00:00:00.000Z"}')))));
select pg_temp.chk((select fx_rate_to_php = 56.25 and net_sales = 900 and net_sales_php = 50625.00 from pg_temp.line('L10')),
                   'USD line converted to PHP with the latest earlier rate (900 x 56.25 = 50,625.00)');
select pg_temp.chk(pg_temp.finish(pg_temp.bol()) = 'partial', 'order-line batch closes as partial');
select pg_temp.chk((select load ->> 'error' like '%PT409%BATCH_NOT_RUNNING%' from pg_temp.load(pg_temp.bol(), pg_temp.page('order_lines', '[]')) load),
                   'a finished batch cannot take more pages');

-- ============ 4. Returns ============
insert into s values ('b_ret', to_jsonb(pg_temp.batch('psg', 'returns')));
select pg_temp.keep('r_ret', pg_temp.load((select val #>> '{}' from s where name = 'b_ret')::uuid, pg_temp.page('returns', jsonb_build_array(
  jsonb_build_object('source_return_id','R1','source_return_line_id','RL1','source_order_id','O1','source_order_line_id','L1',
    'source_product_id','P-1','return_quantity',1,'refund_amount','400.00','tax_refunded','0.00','reason','Wrong size',
    'returned_at','2026-11-25T03:00:00.000Z','currency_code','PHP','source_updated_at','2026-11-25T03:00:00.000Z'),
  jsonb_build_object('source_return_id','R2','source_return_line_id','RL2','source_order_id','O-GONE','source_order_line_id','L-GONE',
    'source_product_id','P-1','return_quantity',1,'refund_amount','10.00','tax_refunded','0.00',
    'returned_at','2026-11-25T03:00:00.000Z','currency_code','PHP','source_updated_at','2026-11-25T03:00:00.000Z')))));
select pg_temp.chk((select r.refund_php = 400 and ch.channel_type = 'Walk-in' and r.date_key = 20261125
                     from core.fact_returns r join core.dim_channel ch using (channel_key) where source_return_line_id = 'RL1'),
                   'a return loads with the channel of its original sale');
select pg_temp.chk((select reasons = '["ORDER_NOT_FOUND"]'::jsonb from integration.quarantine_record where source_record_key = 'RL2'),
                   'a return whose sale is not in the warehouse is quarantined (Order match)');
select pg_temp.finish((select val #>> '{}' from s where name = 'b_ret')::uuid);

-- ============ 5. Control totals and reconciliation ============
-- Completed PSG lines now: L1 (2026-11-20, net 1400), L2 (2026-11-20, net 1000), L10 (2026-11-20, 50625.00 PHP).
-- L13 is Pending on the same day and must NOT be counted (sales measures count Completed only, 20.7).
insert into s values ('b_ct', to_jsonb(pg_temp.batch('psg', 'control_totals')));
select pg_temp.keep('r_ct', pg_temp.load((select val #>> '{}' from s where name = 'b_ct')::uuid, pg_temp.page('control_totals', jsonb_build_array(
  jsonb_build_object('control_date','2026-11-20','order_lines',3,'net_sales','53025.50','source_updated_at','2026-11-30T00:00:00.000Z'),
  jsonb_build_object('control_date','2026-11-21','order_lines',1,'net_sales','10.00','source_updated_at','2026-11-30T00:00:00.000Z')))));
select pg_temp.chk((select status = 'match' and diff_net_sales = 0.50 and loaded_lines = 3 from integration.reconciliation
                     where control_date = '2026-11-20' and org_key = pg_temp.k('psg')::smallint),
                   'reconciliation: PHP 0.50 difference is within the PHP 1.00 tolerance -> match');
select pg_temp.chk((select status = 'mismatch' and diff_net_sales = 10.00 from integration.reconciliation
                     where control_date = '2026-11-21' and org_key = pg_temp.k('psg')::smallint),
                   'reconciliation: a day the warehouse does not match is flagged mismatch');
select pg_temp.chk((select status = 'no_control_total' from integration.reconciliation
                     where control_date = '2026-12-02' and org_key = pg_temp.k('psg')::smallint),
                   'a day with sales but no control total is flagged no_control_total');
select pg_temp.finish((select val #>> '{}' from s where name = 'b_ct')::uuid);

-- ============ 6. Expenses, targets, inventory ============
insert into s values ('b_exp', to_jsonb(pg_temp.batch('psg', 'expenses')));
select pg_temp.load((select val #>> '{}' from s where name = 'b_exp')::uuid, pg_temp.page('expenses', jsonb_build_array(
  jsonb_build_object('source_expense_id','E1','expense_date','2026-11-30','category','Store rent','amount','25000.00',
    'tax_amount','0.00','currency_code','PHP','source_updated_at','2026-11-30T00:00:00.000Z'))));
select pg_temp.chk((select g.group_name = 'Unmapped' and e.amount_php = 25000 and e.date_key = 20261130
                     from core.fact_expenses e join core.dim_expense_category c using (expense_category_key)
                     join core.dim_expense_group g using (expense_group_key) where source_expense_id = 'E1'),
                   'a new expense category waits under the Unmapped group');
select pg_temp.finish((select val #>> '{}' from s where name = 'b_exp')::uuid);
insert into s values ('b_tgt', to_jsonb(pg_temp.batch('psg', 'targets')));
select pg_temp.load((select val #>> '{}' from s where name = 'b_tgt')::uuid, pg_temp.page('targets', jsonb_build_array(
  jsonb_build_object('source_target_id','T1','target_month','2026-11','metric','net_sales','target_amount','100000.00',
    'currency_code','PHP','source_updated_at','2026-10-01T00:00:00.000Z'))));
select pg_temp.chk((select target_month_key = 20261101 and target_amount_php = 100000 from core.fact_targets where source_target_id = 'T1'),
                   'a monthly target keys on the first day of the month');
select pg_temp.finish((select val #>> '{}' from s where name = 'b_tgt')::uuid);
insert into s values ('b_inv', to_jsonb(pg_temp.batch('psg', 'inventory_snapshots')));
select pg_temp.load((select val #>> '{}' from s where name = 'b_inv')::uuid, pg_temp.page('inventory_snapshots', jsonb_build_array(
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-1','quantity_on_hand',7,'quantity_reserved',1,'reorder_level',5,
    'unit_cost','300.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'),
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-2','quantity_on_hand',3,'unit_cost',null,
    'cost_basis','not_tracked','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'))));
select pg_temp.chk((select array_agg(coalesce(inventory_value::text, 'NULL') order by quantity_on_hand) = array['NULL','2100.00']
                     from core.fact_inventory_snapshot where date_key = 20261201),
                   'inventory value = on hand x cost; NULL (not 0) when cost is not tracked');
select pg_temp.finish((select val #>> '{}' from s where name = 'b_inv')::uuid);

-- ============ 7. Who can read what ============
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from core.fact_sales_line') = '4',
                   'an active Executive can read the facts');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*)::text from core.fact_sales_line') = '0',
                   'a pending (inactive) user sees no facts');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from integration.raw_record') = '0'
               and pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select (count(*) > 0)::text from integration.raw_record') = 'true',
                   'raw records are Super Admin only');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'insert into core.fact_adjustment (org_key, date_key, measure, amount_php, reason, created_by) values (1, 20261120, ''net_sales'', 5, ''test reason'', gen_random_uuid()) returning 1') like 'ERR:42501%',
                   'not even a Super Admin can write a fact directly');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from api.v_reconciliation') = '3',
                   'reconciliation is visible through the api view');
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*)::text from core.fact_sales_line', 'anon') like 'ERR:42501%',
                   'anon cannot reach the warehouse');

-- ============ 8. Retention ============
insert into integration.raw_record (batch_id, org_key, entity, source_id, payload, status, received_at)
  values (pg_temp.bol(), pg_temp.k('psg')::smallint, 'order_lines', 'OLD', '{}'::jsonb, 'loaded', now() - interval '31 days'),
         (pg_temp.bol(), pg_temp.k('psg')::smallint, 'order_lines', 'RECENT', '{}'::jsonb, 'loaded', now() - interval '29 days');
select pg_temp.chk(pg_temp.w('select integration.purge_raw_records()::text') = '1', 'the purge removes exactly the one raw record older than 30 days');
select pg_temp.chk(not exists (select 1 from integration.raw_record where source_id = 'OLD')
               and exists (select 1 from integration.raw_record where source_id = 'RECENT'), 'raw record 31 days old gone; 29 days old stays');
select pg_temp.chk((select count(*) > 0 from integration.quarantine_record), 'quarantine is not affected by the raw-record purge');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M4_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
