-- Milestone 5 / migration 26: the daily summary tables of System Documentation 20.7, and their refresh (22.6).
-- Rules:
--   * Sales summaries count COMPLETED orders only (20.7, 21.4).
--   * Amendment A1 (proposed; D22): a missing cost is never 0. Each sales summary carries net sales of costed lines and
--     the number of costed lines, so cost coverage and gross margin (gross profit / net sales of costed lines) can be
--     shown honestly. cogs_php and gross_profit_php sum costed lines only.
--   * Built from core facts only, never from an organization's database.
--   * Rebuilt per (organization, date) for the dates the loader marked as changed, inside one transaction (22.6:
--     "summaries are deleted and rebuilt for the affected dates inside one transaction"), so a reader never sees a
--     half-built day and a rebuild can be repeated safely.

create table reporting.daily_org_channel (
  date_key             int not null references core.dim_date (date_key) on delete restrict,
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  channel_key          smallint not null references core.dim_channel (channel_key) on delete restrict,
  orders               int not null check (orders >= 0),
  lines                int not null check (lines >= 0),
  units                int not null check (units >= 0),
  gross_php            numeric(16,2) not null,
  discount_php         numeric(16,2) not null,
  net_sales_php        numeric(16,2) not null,
  tax_php              numeric(16,2) not null,
  shipping_php         numeric(16,2) not null,
  total_php            numeric(16,2) not null,
  costed_lines         int not null check (costed_lines >= 0 and costed_lines <= lines),
  net_sales_costed_php numeric(16,2) not null,
  cogs_php             numeric(16,2),          -- NULL when no line of the group has a cost (A1)
  gross_profit_php     numeric(16,2),          -- NULL when no line of the group has a cost (A1)
  refreshed_at         timestamptz not null default now(),
  primary key (org_key, date_key, channel_key),
  constraint daily_org_channel_cost_rule check ((costed_lines = 0) = (cogs_php is null) and (cogs_php is null) = (gross_profit_php is null))
);
create index daily_org_channel_date_idx    on reporting.daily_org_channel (date_key);
create index daily_org_channel_channel_idx on reporting.daily_org_channel (channel_key);

create table reporting.daily_product_sales (
  date_key             int not null references core.dim_date (date_key) on delete restrict,
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  product_key          bigint not null references core.dim_product (product_key) on delete restrict,
  channel_key          smallint not null references core.dim_channel (channel_key) on delete restrict,
  orders               int not null check (orders >= 0),
  units                int not null check (units >= 0),
  discount_php         numeric(16,2) not null,
  net_sales_php        numeric(16,2) not null,
  tax_php              numeric(16,2) not null,
  costed_lines         int not null check (costed_lines >= 0),
  net_sales_costed_php numeric(16,2) not null,
  cogs_php             numeric(16,2),
  gross_profit_php     numeric(16,2),
  refreshed_at         timestamptz not null default now(),
  primary key (org_key, date_key, product_key, channel_key),
  constraint daily_product_sales_cost_rule check ((costed_lines = 0) = (cogs_php is null) and (cogs_php is null) = (gross_profit_php is null))
);
create index daily_product_sales_date_idx    on reporting.daily_product_sales (date_key);
create index daily_product_sales_product_idx on reporting.daily_product_sales (product_key);
create index daily_product_sales_channel_idx on reporting.daily_product_sales (channel_key);

create table reporting.daily_returns (
  date_key         int not null references core.dim_date (date_key) on delete restrict,
  org_key          smallint not null references org.organization (org_key) on delete restrict,
  return_lines     int not null check (return_lines >= 0),
  units            int not null check (units >= 0),
  refund_php       numeric(16,2) not null,
  tax_refunded_php numeric(16,2) not null,
  refreshed_at     timestamptz not null default now(),
  primary key (org_key, date_key)
);
create index daily_returns_date_idx on reporting.daily_returns (date_key);

create table reporting.daily_expenses (
  date_key             int not null references core.dim_date (date_key) on delete restrict,
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  expense_category_key smallint not null references core.dim_expense_category (expense_category_key) on delete restrict,
  entries              int not null check (entries >= 0),
  amount_php           numeric(16,2) not null,
  tax_php              numeric(16,2) not null,
  refreshed_at         timestamptz not null default now(),
  primary key (org_key, date_key, expense_category_key)
);
create index daily_expenses_date_idx     on reporting.daily_expenses (date_key);
create index daily_expenses_category_idx on reporting.daily_expenses (expense_category_key);

-- ---------------------------------------------------------------- rebuild one organization's dates
create function reporting.rebuild(p_org smallint, p_fact text, p_dates int[]) returns int
language plpgsql security definer set search_path = '' as $$
declare n int := 0; m int;
begin
  if p_fact = 'sales' then
    delete from reporting.daily_org_channel   where org_key = p_org and date_key = any (p_dates);
    delete from reporting.daily_product_sales where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_org_channel (date_key, org_key, channel_key, orders, lines, units, gross_php, discount_php,
      net_sales_php, tax_php, shipping_php, total_php, costed_lines, net_sales_costed_php, cogs_php, gross_profit_php)
    select f.date_key, f.org_key, f.channel_key, count(distinct f.source_order_id), count(*), sum(f.quantity),
           sum(f.gross_php), sum(f.discount_php), sum(f.net_sales_php), sum(f.tax_php), sum(f.shipping_php), sum(f.total_php),
           count(f.unit_cost), coalesce(sum(f.net_sales_php) filter (where f.unit_cost is not null), 0),
           sum(f.cogs_php), sum(f.gross_profit_php)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.channel_key;
    get diagnostics m = row_count; n := n + m;
    insert into reporting.daily_product_sales (date_key, org_key, product_key, channel_key, orders, units, discount_php,
      net_sales_php, tax_php, costed_lines, net_sales_costed_php, cogs_php, gross_profit_php)
    select f.date_key, f.org_key, f.product_key, f.channel_key, count(distinct f.source_order_id), sum(f.quantity),
           sum(f.discount_php), sum(f.net_sales_php), sum(f.tax_php),
           count(f.unit_cost), coalesce(sum(f.net_sales_php) filter (where f.unit_cost is not null), 0),
           sum(f.cogs_php), sum(f.gross_profit_php)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.product_key, f.channel_key;
    get diagnostics m = row_count; n := n + m;
  elsif p_fact = 'returns' then
    delete from reporting.daily_returns where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_returns (date_key, org_key, return_lines, units, refund_php, tax_refunded_php)
    select date_key, org_key, count(*), sum(return_quantity), sum(refund_php), sum(tax_refunded_php)
      from core.fact_returns where org_key = p_org and date_key = any (p_dates) group by date_key, org_key;
    get diagnostics n = row_count;
  elsif p_fact = 'expenses' then
    delete from reporting.daily_expenses where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_expenses (date_key, org_key, expense_category_key, entries, amount_php, tax_php)
    select date_key, org_key, expense_category_key, count(*), sum(amount_php), sum(tax_php)
      from core.fact_expenses where org_key = p_org and date_key = any (p_dates)
     group by date_key, org_key, expense_category_key;
    get diagnostics n = row_count;
  end if;
  -- 'inventory' and 'targets' have no summary table (20.7 reads them through views)
  return n;
end $$;

-- Process the changed-date queue: take every mark (deleting it), rebuild those (organization, fact) dates, all in one
-- transaction. If a rebuild fails the transaction rolls back and the marks come back; a mark added meanwhile by a
-- concurrent load is a new row and stays queued. No temporary tables (this runs with the owner's rights).
create function reporting.refresh_changed() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_work jsonb; r jsonb; v_rows int := 0; v_dates int := 0;
begin
  with taken as (delete from integration.changed_date returning org_key, fact, date_key)
  select coalesce(jsonb_agg(jsonb_build_object('org_key', org_key, 'fact', fact, 'dates', dates)), '[]')
    into v_work
    from (select org_key, fact, array_agg(date_key order by date_key) as dates from taken group by org_key, fact) g;
  for r in select value from jsonb_array_elements(v_work) loop
    v_rows := v_rows + reporting.rebuild((r ->> 'org_key')::smallint, r ->> 'fact',
                                         array(select jsonb_array_elements_text(r -> 'dates')::int));
    v_dates := v_dates + jsonb_array_length(r -> 'dates');
  end loop;
  return jsonb_build_object('dates', v_dates, 'rows', v_rows);
end $$;

-- Full rebuild of every summary for one organization (repair after a backfill, or after a mapping change).
create function reporting.rebuild_all(p_org smallint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_s int[]; v_r int[]; v_e int[]; n int := 0;
begin
  select coalesce(array_agg(distinct date_key), '{}') into v_s
    from (select date_key from core.fact_sales_line where org_key = p_org
          union select date_key from reporting.daily_org_channel where org_key = p_org) x;
  select coalesce(array_agg(distinct date_key), '{}') into v_r
    from (select date_key from core.fact_returns where org_key = p_org
          union select date_key from reporting.daily_returns where org_key = p_org) x;
  select coalesce(array_agg(distinct date_key), '{}') into v_e
    from (select date_key from core.fact_expenses where org_key = p_org
          union select date_key from reporting.daily_expenses where org_key = p_org) x;
  n := reporting.rebuild(p_org, 'sales', v_s) + reporting.rebuild(p_org, 'returns', v_r) + reporting.rebuild(p_org, 'expenses', v_e);
  return jsonb_build_object('org_key', p_org, 'rows', n);
end $$;

revoke all on function reporting.rebuild(smallint, text, int[]), reporting.refresh_changed(), reporting.rebuild_all(smallint)
  from public, anon, authenticated;
grant usage on schema reporting to omnispace_worker;
grant execute on function reporting.refresh_changed(), reporting.rebuild_all(smallint) to omnispace_worker;
