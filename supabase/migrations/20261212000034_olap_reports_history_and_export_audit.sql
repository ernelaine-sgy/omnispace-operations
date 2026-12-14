-- Migration 34 (was the OLAP branch's migration 30): what the OLAP Explorer still needed after its first build.
--   1. The report catalog and the run history of ready-made reports (System Documentation 20.5 report_catalog and
--      report_run, FR-29, flow 23.7: "Save the run in history: who, when, scope"; a failed run writes an audit entry).
--   2. An audit entry for every CSV export (FR-28, flow 23.12: "Write audit entry: who, what, filters, row count").
--   3. The stock coverage report (4.5.1: Organization, Category, Product; On hand, Days of inventory; slice and
--      drill-down). Days of inventory = on hand / (units sold in the last 30 days / 30) (20.9). Inventory is
--      semi-additive (18.x): it is added across products and organizations, never across dates, so every row reads the
--      latest snapshot each organization sent (reporting.v_inventory_current, migration 27). A ratio at a higher level is
--      sum over sum (21.6), worked out here, never in the browser.
--
-- Migration 30 (admin monitoring and egress) has its own export log and report-run ledger. The owner chose this
-- design on 2026-12-16, so section 0 removes migration 30's versions first; everything else in migration 30 stays.
-- Neither had callers: lib/platform.js defines logExportEvent and logReportRun, and nothing calls them.
-- Depends on migrations 27, 28 (reporting layer) and 30. Rollback: supabase/rollback/rollback_m34_olap_app.sql.

-- ---------------------------------------------------------------- 0. replace migration 30's export log and run ledger
-- Two api.log_export functions would make a call with screen, row count and details ambiguous, and two run histories
-- would disagree. The ledger is append-only; removing it removes its rows (none are expected: nothing writes to it).
drop function api.log_export(text, text, integer, text, jsonb);
drop function api.log_report_run(text, text, jsonb, integer, integer, text, text);
drop view api.v_report_runs;
drop table integration.report_run;

-- ---------------------------------------------------------------- 1. report catalog (20.5)
create table app.report_catalog (
  report_code        text primary key check (report_code ~ '^RPT-[0-9]{3}$'),
  report_name        text not null unique check (length(btrim(report_name)) between 1 and 120),
  report_type        text not null check (report_type in ('Sales summary','Inventory status','Product performance',
                       'Customer insights','Channel mix','Profitability','Expenses and targets')),
  description        text not null check (length(btrim(description)) between 1 and 500),
  default_scope      text not null default 'all' check (default_scope in ('all','one_organization')),
  default_date_range text not null check (default_date_range ~ '^[a-z0-9_]{1,32}$'),
  olap_operation     text not null check (olap_operation in ('roll-up','drill-down','slice','dice','pivot','cube','none')),
  is_active          boolean not null default true
);
comment on table app.report_catalog is 'Fixed list of ready-made reports (4.5.1). Seeded here; there is no write path from the browser.';

-- The nine reports of 4.5.1, in the order of the catalog. Where 4.5.1 names two operations, the main one is kept:
-- "Roll-up with ratio" is roll-up, "Slice and drill-down" is drill-down (the slice is the organization filter).
insert into app.report_catalog (report_code, report_name, report_type, description, default_date_range, olap_operation) values
  ('RPT-001', 'Net sales by organization, by month', 'Sales summary',
   'Monthly net sales per organization, with organization subtotals and a company total.', 'last_12_months', 'roll-up'),
  ('RPT-002', 'Organization to category to product', 'Product performance',
   'Net sales and units from each organization down to its categories and products.', 'last_12_months', 'drill-down'),
  ('RPT-003', 'Online only sales', 'Channel mix',
   'Net sales and orders of the Online channel per organization.', 'last_12_months', 'slice'),
  ('RPT-004', 'Two organizations, three categories, last quarter', 'Profitability',
   'Net sales and gross margin for chosen organizations and categories in the last full quarter.', 'last_quarter', 'dice'),
  ('RPT-005', 'Region by channel by quarter', 'Channel mix',
   'Net sales per region and quarter, with channels as columns.', 'last_12_months', 'pivot'),
  ('RPT-006', 'All subtotal combinations of organization and channel', 'Channel mix',
   'Orders and net sales for every combination of organization and channel, with every subtotal.', 'last_12_months', 'cube'),
  ('RPT-007', 'Walk-in versus online percentage', 'Channel mix',
   'Share of orders and net sales by channel, per organization and month.', 'last_12_months', 'roll-up'),
  ('RPT-008', 'Discount and tax summary', 'Sales summary',
   'Discounts given and taxes charged per organization and month.', 'last_12_months', 'roll-up'),
  ('RPT-009', 'Stock coverage by product', 'Inventory status',
   'Stock on hand and days of inventory from each organization down to its categories and products, at the latest snapshot.',
   'latest_snapshot', 'drill-down');

-- ---------------------------------------------------------------- 1b. report run history (20.5)
create table app.report_run (
  run_id      uuid primary key default gen_random_uuid(),
  report_code text not null references app.report_catalog (report_code) on delete restrict,
  run_by      uuid references app.profiles (id) on delete set null,   -- users are archived, not deleted (13.x)
  org_scope   smallint references org.organization (org_key) on delete restrict,  -- empty means all organizations
  date_from   date,
  date_to     date,
  currency    char(3) not null default 'PHP' check (currency in ('PHP','USD')),
  status      text not null default 'running' check (status in ('running','ready','failed')),
  row_count   int check (row_count is null or row_count >= 0),
  run_at      timestamptz not null default now(),
  constraint report_run_dates check ((date_from is null) = (date_to is null) and (date_to is null or date_to >= date_from))
);
comment on table app.report_run is 'History of ready-made report runs (FR-29). Written only by api.report_run_start/finish; a run only moves running -> ready or failed.';
create index report_run_time_idx   on app.report_run (run_at desc);
create index report_run_report_idx on app.report_run (report_code, run_at desc);
create index report_run_by_idx     on app.report_run (run_by);

alter table app.report_catalog enable row level security;
alter table app.report_run enable row level security;
grant select on app.report_catalog, app.report_run to authenticated;
-- Both roles use the ready-made reports, and the history shows who ran what (23.7), so every ACTIVE user reads it.
create policy report_catalog_select on app.report_catalog for select to authenticated using ((select app.is_active()));
create policy report_run_select on app.report_run for select to authenticated using ((select app.is_active()));
-- No insert, update or delete grant exists for authenticated or anon: every write goes through the functions below.

create view api.v_report_catalog with (security_invoker = true) as
  select report_code, report_name, report_type, description, default_scope, default_date_range, olap_operation
    from app.report_catalog where is_active;

create view api.v_report_runs with (security_invoker = true) as
  select r.run_id, r.report_code, c.report_name, r.run_by, p.full_name as run_by_name, r.org_scope, o.org_code,
         r.date_from, r.date_to, r.currency, r.status, r.row_count, r.run_at
    from app.report_run r
    join app.report_catalog c on c.report_code = r.report_code
    left join app.profiles p on p.id = r.run_by
    left join org.organization o on o.org_key = r.org_scope;
grant select on api.v_report_catalog, api.v_report_runs to authenticated;

-- Start a run: "Save the run in history: who, when, scope" happens before the report runs (23.7).
create function api.report_run_start(p_report_code text, p_org_code text default null, p_date_from date default null,
  p_date_to date default null, p_currency text default 'PHP') returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_id uuid;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.is_active() then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if not exists (select 1 from app.report_catalog where report_code = p_report_code and is_active) then
    raise exception 'UNKNOWN_REPORT' using errcode = 'PT400';
  end if;
  if p_org_code is not null then
    select org_key into v_org from org.organization where org_code = p_org_code;
    if v_org is null then raise exception 'UNKNOWN_ORGANIZATION' using errcode = 'PT400'; end if;
  end if;
  if (p_date_from is null) <> (p_date_to is null) or p_date_to < p_date_from or p_date_to - p_date_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  if p_currency is null or p_currency not in ('PHP','USD') then raise exception 'BAD_CURRENCY' using errcode = 'PT400'; end if;
  insert into app.report_run (report_code, run_by, org_scope, date_from, date_to, currency)
  values (p_report_code, (select auth.uid()), v_org, p_date_from, p_date_to, p_currency)
  returning run_id into v_id;
  return v_id;
end $$;

-- Finish a run the caller started. A failed run writes an audit entry with the reason (23.7).
create function api.report_run_finish(p_run_id uuid, p_status text, p_row_count int default null, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare r app.report_run;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.is_active() then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_status is null or p_status not in ('ready','failed') then raise exception 'BAD_STATUS' using errcode = 'PT400'; end if;
  if p_row_count is not null and (p_row_count < 0 or p_row_count > 1000000) then raise exception 'BAD_ROW_COUNT' using errcode = 'PT400'; end if;
  select * into r from app.report_run where run_id = p_run_id for update;
  -- someone else's run, or no run at all: the same answer, so run ids cannot be probed
  if r.run_id is null or r.run_by is distinct from (select auth.uid()) then raise exception 'UNKNOWN_RUN' using errcode = 'PT400'; end if;
  if r.status <> 'running' then raise exception 'RUN_ALREADY_FINISHED' using errcode = 'PT400'; end if;
  update app.report_run set status = p_status, row_count = case when p_status = 'ready' then p_row_count end
   where run_id = p_run_id;
  if p_status = 'failed' then
    perform audit.write_event('report.run', 'app.report_run', p_run_id::text, r.org_scope, 'failed',
      jsonb_build_object('report_code', r.report_code, 'date_from', r.date_from, 'date_to', r.date_to,
                         'currency', r.currency, 'reason', left(coalesce(p_reason, 'not given'), 300)));
  end if;
end $$;

-- ---------------------------------------------------------------- 2. CSV export audit entry (FR-28, 23.12)
-- The browser calls this BEFORE it hands over the file. It records who (the caller), what (screen and report), the
-- filters and layout, and the row count. Only known keys are accepted, so the log holds a description of the query,
-- never the exported rows. More than 20,000 rows is refused: the user is asked to narrow the filters (23.12).
create function api.log_export(p_screen text, p_row_count int, p_details jsonb default '{}'::jsonb,
  p_report_code text default null) returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  c_keys constant text[] := array['source','file_name','view','mode','dimensions','measures','date_from','date_to',
    'filters','pivot_columns','level','currency'];
  v_cap int; v_org smallint; k text; v_one jsonb;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.is_active() then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_screen is null or p_screen not in ('olap_explorer','ready_report') then raise exception 'BAD_SCREEN' using errcode = 'PT400'; end if;
  if p_report_code is not null and not exists (select 1 from app.report_catalog where report_code = p_report_code) then
    raise exception 'UNKNOWN_REPORT' using errcode = 'PT400';
  end if;
  if (p_screen = 'ready_report') <> (p_report_code is not null) then raise exception 'BAD_SCREEN' using errcode = 'PT400'; end if;
  select coalesce((select (setting_value #>> '{}')::int from app.system_settings where setting_key = 'export_row_limit'), 20000)
    into v_cap;
  v_cap := least(v_cap, 20000);
  if p_row_count is null or p_row_count < 0 then raise exception 'BAD_ROW_COUNT' using errcode = 'PT400'; end if;
  if p_row_count > v_cap then raise exception 'TOO_MANY_ROWS' using errcode = 'PT400'; end if;
  if p_details is null or jsonb_typeof(p_details) <> 'object' or length(p_details::text) > 8000 then
    raise exception 'BAD_DETAILS' using errcode = 'PT400';
  end if;
  for k in select jsonb_object_keys(p_details) loop
    if not (k = any (c_keys)) then raise exception 'BAD_DETAILS' using errcode = 'PT400'; end if;
  end loop;
  if p_details ? 'source' and (p_details ->> 'source') not in ('warehouse','demo') then raise exception 'BAD_DETAILS' using errcode = 'PT400'; end if;
  -- the organization concerned: set only when the export is sliced to exactly one organization
  v_one := p_details #> '{filters,organization}';
  if jsonb_typeof(v_one) = 'array' and jsonb_array_length(v_one) = 1 then
    select org_key into v_org from org.organization where org_code = v_one ->> 0;
  end if;
  return audit.write_event('export.csv',
    case when p_screen = 'ready_report' then 'app.report_catalog' else 'olap_explorer' end, p_report_code, v_org, 'success',
    jsonb_build_object('screen', p_screen, 'row_count', p_row_count) || p_details);
end $$;

-- ---------------------------------------------------------------- 3. stock coverage (4.5.1, 20.9)
-- One row per product at its organization's latest snapshot, with the category it is mapped to.
create view reporting.v_stock_coverage with (security_invoker = true) as
select i.org_key, i.org_code as organization, cat.category_name as category, i.product_key, i.product_name as product,
       i.sku, i.quantity_on_hand, i.reorder_level, i.stock_status, i.units_sold_30d, i.snapshot_date
  from reporting.v_inventory_current i
  join core.dim_product p on p.product_key = i.product_key
  join core.dim_subcategory sub on sub.subcategory_key = p.subcategory_key
  join core.dim_category cat on cat.category_key = sub.category_key;
grant select on reporting.v_stock_coverage to authenticated;

-- p_level: organization, category or product (the drill-down path of 4.5.1). p_filters: {"organization": [...],
-- "category": [...]} (the slice). Grouping always keeps the organization, because each organization has its own
-- snapshot date. Days of inventory of a group = sum(on hand) / (sum(units sold in 30 days) / 30); empty when nothing
-- sold. The company total is computed by the same rule over the same rows.
create function api.stock_coverage(p_level text, p_filters jsonb default '{}'::jsonb, p_limit int default 1000)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare v_org text[]; v_cat text[]; v_rows jsonb; v_total jsonb; v_n int; k text;
begin
  if not coalesce((select app.is_active()), false) then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_level is null or p_level not in ('organization','category','product') then raise exception 'BAD_LEVEL' using errcode = 'PT400'; end if;
  if p_limit is null or p_limit not between 1 and 5000 then raise exception 'BAD_LIMIT' using errcode = 'PT400'; end if;
  if p_filters is null or jsonb_typeof(p_filters) <> 'object' then raise exception 'BAD_FILTERS' using errcode = 'PT400'; end if;
  for k in select jsonb_object_keys(p_filters) loop
    if k not in ('organization','category') then raise exception 'UNKNOWN_FILTER_DIMENSION' using errcode = 'PT400'; end if;
    if jsonb_typeof(p_filters -> k) <> 'array' or jsonb_array_length(p_filters -> k) not between 1 and 200 then
      raise exception 'BAD_FILTER_VALUES' using errcode = 'PT400';
    end if;
  end loop;
  v_org := array(select jsonb_array_elements_text(p_filters -> 'organization'));
  v_cat := array(select jsonb_array_elements_text(p_filters -> 'category'));

  with base as (
    select * from reporting.v_stock_coverage
     where (cardinality(v_org) = 0 or organization = any (v_org))
       and (cardinality(v_cat) = 0 or category = any (v_cat))),
  g as (
    select organization,
           case when p_level <> 'organization' then category end as category,
           case when p_level = 'product' then product_key end as product_key,
           case when p_level = 'product' then max(product) end as product,
           case when p_level = 'product' then max(sku) end as sku,
           count(*)::int as products,
           sum(quantity_on_hand)::bigint as on_hand,
           sum(units_sold_30d)::bigint as units_sold_30d,
           case when sum(units_sold_30d) > 0 then round(sum(quantity_on_hand) / (sum(units_sold_30d) / 30.0), 1) end as days_of_inventory,
           (count(*) filter (where stock_status = 'Out of stock'))::int as out_of_stock,
           (count(*) filter (where stock_status = 'Low stock'))::int as low_stock,
           max(snapshot_date) as snapshot_date
      from base
     group by 1, 2, 3
     order by organization, category nulls last, product nulls last, product_key
     limit p_limit + 1)
  select coalesce(jsonb_agg(to_jsonb(g) - case when p_level = 'product' then '' else 'product_key' end
                            order by organization, category nulls last, product nulls last, product_key), '[]'::jsonb),
         count(*)
    into v_rows, v_n from g;
  if v_n > p_limit then v_rows := v_rows - p_limit; end if;

  select jsonb_build_object('products', count(*)::int, 'on_hand', sum(quantity_on_hand)::bigint,
           'units_sold_30d', sum(units_sold_30d)::bigint,
           'days_of_inventory', case when sum(units_sold_30d) > 0 then round(sum(quantity_on_hand) / (sum(units_sold_30d) / 30.0), 1) end,
           'out_of_stock', (count(*) filter (where stock_status = 'Out of stock'))::int,
           'low_stock', (count(*) filter (where stock_status = 'Low stock'))::int,
           'first_snapshot_date', min(snapshot_date), 'last_snapshot_date', max(snapshot_date))
    into v_total
    from reporting.v_stock_coverage
   where (cardinality(v_org) = 0 or organization = any (v_org))
     and (cardinality(v_cat) = 0 or category = any (v_cat));

  return jsonb_build_object('level', p_level, 'filters', p_filters, 'truncated', v_n > p_limit,
    'row_count', least(v_n, p_limit), 'rows', v_rows, 'total', v_total);
end $$;

-- ---------------------------------------------------------------- who may call what
revoke all on function api.report_run_start(text, text, date, date, text), api.report_run_finish(uuid, text, int, text),
  api.log_export(text, int, jsonb, text), api.stock_coverage(text, jsonb, int) from public, anon;
grant execute on function api.report_run_start(text, text, date, date, text), api.report_run_finish(uuid, text, int, text),
  api.log_export(text, int, jsonb, text), api.stock_coverage(text, jsonb, int) to authenticated;

select audit.write_event('migration.olap_reports_history_and_export_audit', 'app', null, null, 'success',
  '{"migration":34,"source":"System Documentation 4.5.1, FR-28, FR-29, 20.5, 20.9, 23.7, 23.12",
    "adds":"report_catalog, report_run, export audit, stock coverage",
    "replaces":"migration 30 api.log_export, api.log_report_run, api.v_report_runs, integration.report_run"}'::jsonb, 'system');
