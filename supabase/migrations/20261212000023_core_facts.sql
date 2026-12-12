-- Milestone 4 / migration 23: fact tables (System Documentation 18.4, 20.3, 22.4), source control totals, and the
-- staging raw_record table (20.6). Grains, from 22.4, each enforced by a unique key:
--   fact_sales_line          one row per order line            org_key + source_order_id + line_no
--   fact_returns             one row per returned line         org_key + source_return_line_id (contract v1.3 line ID)
--   fact_inventory_snapshot  one row per product per day       org_key + date_key + product_key
--   fact_expenses            one row per expense entry         org_key + source_expense_id
--   fact_targets             one row per org, month and metric org_key + target_month_key + metric
--   fact_adjustment          one row per logged correction     adjustment_id (append-only)
-- Money arithmetic is done by GENERATED columns, so net = gross - discount, total = net + tax + shipping and
-- gross profit = net - cogs hold by construction. PHP columns round each measure to the centavo (20.3: "within one
-- centavo"). Cost may be NULL (cost_basis not_tracked, decision D22): then cogs and gross profit are NULL, never 0.

create table core.fact_sales_line (
  sales_line_key       bigint generated always as identity primary key,
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  source_order_id      text collate "C" not null check (length(source_order_id) between 1 and 64),
  source_order_line_id text collate "C" not null check (length(source_order_line_id) between 1 and 64),
  line_no              int not null check (line_no >= 1),
  order_ts             timestamptz not null,
  date_key             int not null references core.dim_date (date_key) on delete restrict,
  product_key          bigint not null references core.dim_product (product_key) on delete restrict,
  channel_key          smallint not null references core.dim_channel (channel_key) on delete restrict,
  customer_key         bigint not null references core.dim_customer (customer_key) on delete restrict,
  city_key             int not null references core.dim_city (city_key) on delete restrict,
  payment_method_key   smallint not null references core.dim_payment_method (payment_method_key) on delete restrict,
  status_key           smallint not null references core.dim_order_status (status_key) on delete restrict,
  source_status        text,
  quantity             int not null check (quantity > 0),
  unit_price           numeric(14,2) not null check (unit_price >= 0),
  discount_amount      numeric(14,2) not null check (discount_amount >= 0),
  tax_amount           numeric(14,2) not null check (tax_amount >= 0),
  shipping_fee         numeric(14,2) not null check (shipping_fee >= 0),
  unit_cost            numeric(14,2) check (unit_cost >= 0),
  cost_basis           text not null check (cost_basis in ('at_sale','standard','not_tracked')),
  discount_basis       text not null check (discount_basis in ('tracked','not_tracked')),
  product_identity     text not null default 'known' check (product_identity in ('known','deleted_or_unknown')),
  currency_code        char(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  fx_rate_to_php       numeric(18,6) not null check (fx_rate_to_php > 0),
  gross_amount         numeric(14,2) generated always as (quantity * unit_price) stored,
  net_sales            numeric(14,2) generated always as (quantity * unit_price - discount_amount) stored,
  total_amount         numeric(14,2) generated always as (quantity * unit_price - discount_amount + tax_amount + shipping_fee) stored,
  cogs                 numeric(14,2) generated always as (quantity * unit_cost) stored,
  gross_profit         numeric(14,2) generated always as (quantity * unit_price - discount_amount - quantity * unit_cost) stored,
  gross_php            numeric(14,2) generated always as (round(quantity * unit_price * fx_rate_to_php, 2)) stored,
  discount_php         numeric(14,2) generated always as (round(discount_amount * fx_rate_to_php, 2)) stored,
  net_sales_php        numeric(14,2) generated always as (round((quantity * unit_price - discount_amount) * fx_rate_to_php, 2)) stored,
  tax_php              numeric(14,2) generated always as (round(tax_amount * fx_rate_to_php, 2)) stored,
  shipping_php         numeric(14,2) generated always as (round(shipping_fee * fx_rate_to_php, 2)) stored,
  total_php            numeric(14,2) generated always as (round((quantity * unit_price - discount_amount + tax_amount + shipping_fee) * fx_rate_to_php, 2)) stored,
  cogs_php             numeric(14,2) generated always as (round(quantity * unit_cost * fx_rate_to_php, 2)) stored,
  gross_profit_php     numeric(14,2) generated always as (round((quantity * unit_price - discount_amount - quantity * unit_cost) * fx_rate_to_php, 2)) stored,
  source_updated_at    timestamptz not null,
  batch_id             uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at            timestamptz not null default now(),
  constraint fact_sales_line_grain   unique (org_key, source_order_id, line_no),
  constraint fact_sales_line_line_id unique (org_key, source_order_line_id),
  constraint fact_sales_line_net_not_negative check (quantity * unit_price - discount_amount >= 0),
  constraint fact_sales_line_cost_basis check ((cost_basis = 'not_tracked') = (unit_cost is null)),
  constraint fact_sales_line_php_one check (currency_code <> 'PHP' or fx_rate_to_php = 1)
);
create index fact_sales_line_date_idx     on core.fact_sales_line (org_key, date_key);
create index fact_sales_line_product_idx  on core.fact_sales_line (product_key);
create index fact_sales_line_channel_idx  on core.fact_sales_line (channel_key);
create index fact_sales_line_customer_idx on core.fact_sales_line (customer_key);
create index fact_sales_line_city_idx     on core.fact_sales_line (city_key);
create index fact_sales_line_payment_idx  on core.fact_sales_line (payment_method_key);
create index fact_sales_line_status_idx   on core.fact_sales_line (status_key);
create index fact_sales_line_dim_date_idx on core.fact_sales_line (date_key);
create index fact_sales_line_batch_idx    on core.fact_sales_line (batch_id);

create table core.fact_returns (
  return_key            bigint generated always as identity primary key,
  org_key               smallint not null references org.organization (org_key) on delete restrict,
  source_return_id      text collate "C" not null check (length(source_return_id) between 1 and 64),
  source_return_line_id text collate "C" not null check (length(source_return_line_id) between 1 and 64),
  source_order_id       text collate "C" not null,
  source_order_line_id  text collate "C" not null,
  returned_at           timestamptz not null,
  date_key              int not null references core.dim_date (date_key) on delete restrict,
  product_key           bigint not null references core.dim_product (product_key) on delete restrict,
  channel_key           smallint not null references core.dim_channel (channel_key) on delete restrict,  -- from the original sale
  return_quantity       int not null check (return_quantity > 0),
  refund_amount         numeric(14,2) not null check (refund_amount >= 0),
  tax_refunded          numeric(14,2) not null check (tax_refunded >= 0),
  reason                text,
  restocked             boolean,
  currency_code         char(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  fx_rate_to_php        numeric(18,6) not null check (fx_rate_to_php > 0),
  refund_php            numeric(14,2) generated always as (round(refund_amount * fx_rate_to_php, 2)) stored,
  tax_refunded_php      numeric(14,2) generated always as (round(tax_refunded * fx_rate_to_php, 2)) stored,
  source_updated_at     timestamptz not null,
  batch_id              uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at             timestamptz not null default now(),
  constraint fact_returns_grain unique (org_key, source_return_line_id),
  constraint fact_returns_php_one check (currency_code <> 'PHP' or fx_rate_to_php = 1)
);
create index fact_returns_date_idx    on core.fact_returns (org_key, date_key);
create index fact_returns_dim_date_idx on core.fact_returns (date_key);
create index fact_returns_product_idx on core.fact_returns (product_key);
create index fact_returns_channel_idx on core.fact_returns (channel_key);
create index fact_returns_batch_idx   on core.fact_returns (batch_id);

create table core.fact_inventory_snapshot (
  org_key             smallint not null references org.organization (org_key) on delete restrict,
  date_key            int not null references core.dim_date (date_key) on delete restrict,
  product_key         bigint not null references core.dim_product (product_key) on delete restrict,
  quantity_on_hand    int not null,
  quantity_reserved   int check (quantity_reserved >= 0),
  reorder_level       int check (reorder_level >= 0),
  unit_cost           numeric(14,2) check (unit_cost >= 0),
  cost_basis          text not null check (cost_basis in ('at_sale','standard','not_tracked')),
  currency_code       char(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  fx_rate_to_php      numeric(18,6) not null check (fx_rate_to_php > 0),
  inventory_value     numeric(16,2) generated always as (greatest(quantity_on_hand, 0) * unit_cost) stored,
  inventory_value_php numeric(16,2) generated always as (round(greatest(quantity_on_hand, 0) * unit_cost * fx_rate_to_php, 2)) stored,
  source_updated_at   timestamptz not null,
  batch_id            uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at           timestamptz not null default now(),
  primary key (org_key, date_key, product_key),
  constraint fact_inventory_cost_basis check ((cost_basis = 'not_tracked') = (unit_cost is null))
);
create index fact_inventory_date_idx    on core.fact_inventory_snapshot (date_key);
create index fact_inventory_product_idx on core.fact_inventory_snapshot (product_key);
create index fact_inventory_batch_idx   on core.fact_inventory_snapshot (batch_id);

create table core.fact_expenses (
  expense_key          bigint generated always as identity primary key,
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  source_expense_id    text collate "C" not null check (length(source_expense_id) between 1 and 64),
  date_key             int not null references core.dim_date (date_key) on delete restrict,
  expense_category_key smallint not null references core.dim_expense_category (expense_category_key) on delete restrict,
  source_category      text not null,
  description          text,
  amount               numeric(14,2) not null check (amount >= 0),
  tax_amount           numeric(14,2) not null check (tax_amount >= 0),
  currency_code        char(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  fx_rate_to_php       numeric(18,6) not null check (fx_rate_to_php > 0),
  amount_php           numeric(14,2) generated always as (round(amount * fx_rate_to_php, 2)) stored,
  tax_php              numeric(14,2) generated always as (round(tax_amount * fx_rate_to_php, 2)) stored,
  source_updated_at    timestamptz not null,
  batch_id             uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at            timestamptz not null default now(),
  constraint fact_expenses_grain unique (org_key, source_expense_id)
);
create index fact_expenses_date_idx     on core.fact_expenses (org_key, date_key);
create index fact_expenses_dim_date_idx on core.fact_expenses (date_key);
create index fact_expenses_category_idx on core.fact_expenses (expense_category_key);
create index fact_expenses_batch_idx    on core.fact_expenses (batch_id);

create table core.fact_targets (
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  target_month_key  int not null references core.dim_date (date_key) on delete restrict,
  metric            text not null check (metric in ('net_sales','gross_profit','orders')),
  source_target_id  text collate "C" not null check (length(source_target_id) between 1 and 64),
  target_amount     numeric(16,2) not null check (target_amount >= 0),
  currency_code     char(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  fx_rate_to_php    numeric(18,6) not null check (fx_rate_to_php > 0),
  target_amount_php numeric(16,2) generated always as (round(target_amount * fx_rate_to_php, 2)) stored,
  source_updated_at timestamptz not null,
  batch_id          uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at         timestamptz not null default now(),
  primary key (org_key, target_month_key, metric),
  constraint fact_targets_first_of_month check (target_month_key % 100 = 1),
  constraint fact_targets_source_id unique (org_key, source_target_id)
);
create index fact_targets_month_idx on core.fact_targets (target_month_key);
create index fact_targets_batch_idx on core.fact_targets (batch_id);

-- Super Admin corrections (20.3). Never edited or deleted. Posted only through an audited RPC (later milestone).
create table core.fact_adjustment (
  adjustment_id bigint generated always as identity primary key,
  org_key       smallint not null references org.organization (org_key) on delete restrict,
  date_key      int not null references core.dim_date (date_key) on delete restrict,
  measure       text not null check (measure in ('net_sales','discount','tax','shipping','cogs','expense','refund')),
  amount_php    numeric(14,2) not null check (amount_php <> 0),
  reason        text not null check (length(btrim(reason)) >= 5),
  created_by    uuid not null,     -- profile id; no FK so history outlives users
  created_at    timestamptz not null default now()
);
create index fact_adjustment_org_date_idx on core.fact_adjustment (org_key, date_key);
create index fact_adjustment_date_idx     on core.fact_adjustment (date_key);
create trigger trg_fact_adjustment_append_only before update or delete or truncate on core.fact_adjustment
  for each statement execute function integration.block_mutation();

-- The organization's own daily totals (contract entity control_totals): Completed lines and net sales per Manila day.
create table core.source_control_total (
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  control_date      date not null,
  order_lines       int not null check (order_lines >= 0),
  net_sales         numeric(16,2) not null check (net_sales >= 0),
  source_updated_at timestamptz not null,
  batch_id          uuid not null references integration.sync_batch (batch_id) on delete restrict,
  loaded_at         timestamptz not null default now(),
  primary key (org_key, control_date)
);
create index source_control_total_batch_idx on core.source_control_total (batch_id);

-- Result of the last reconciliation per organization and day (22.6 Reconciliation check).
create table integration.reconciliation (
  org_key            smallint not null references org.organization (org_key) on delete restrict,
  control_date       date not null,
  control_lines      int,
  control_net_sales  numeric(16,2),
  loaded_lines       int not null,
  loaded_net_sales   numeric(16,2) not null,
  diff_net_sales     numeric(16,2),
  tolerance_php      numeric(16,2) not null,
  status             text not null check (status in ('match','mismatch','no_control_total')),
  checked_at         timestamptz not null default now(),
  primary key (org_key, control_date),
  constraint reconciliation_status_rule check (
       (status = 'no_control_total' and control_net_sales is null)
    or (status = 'match'    and control_net_sales is not null and abs(diff_net_sales) <= tolerance_php and control_lines = loaded_lines)
    or (status = 'mismatch' and control_net_sales is not null and (abs(diff_net_sales) > tolerance_php or control_lines <> loaded_lines)))
);

-- Dates whose facts changed and whose daily summaries must be rebuilt (consumed by the reporting refresh).
create table integration.changed_date (
  org_key  smallint not null references org.organization (org_key) on delete restrict,
  fact     text not null check (fact in ('sales','returns','inventory','expenses','targets')),
  date_key int not null references core.dim_date (date_key) on delete restrict,
  marked_at timestamptz not null default now(),
  primary key (org_key, fact, date_key)
);
create index changed_date_date_idx on integration.changed_date (date_key);

-- ---------------------------------------------------------------- staging (20.6): exactly what was received
create table integration.raw_record (
  raw_id            bigint generated always as identity primary key,
  batch_id          uuid not null references integration.sync_batch (batch_id) on delete restrict,
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  entity            text not null check (integration.is_contract_entity(entity)),
  source_id         text collate "C",
  source_updated_at timestamptz,
  payload           jsonb not null,
  status            text not null check (status in ('loaded','unchanged','deleted','rejected')),
  reject_reasons    jsonb check (reject_reasons is null or jsonb_typeof(reject_reasons) = 'array'),
  received_at       timestamptz not null default now(),
  constraint raw_record_reject_reasons check ((status = 'rejected') = (reject_reasons is not null))
);
comment on table integration.raw_record is
  'Staging (System Documentation 20.6): every record exactly as received, with its outcome. loaded = fact or dimension '
  'written; unchanged = an older or identical version (correction rule); deleted = tombstone applied; rejected = also in '
  'quarantine. Kept raw_retention_days (30), then purged by integration.purge_raw_records(). Super Admin only.';
create index raw_record_batch_idx  on integration.raw_record (batch_id);
create index raw_record_org_idx    on integration.raw_record (org_key, entity, received_at);
create index raw_record_age_idx    on integration.raw_record (received_at);
create trigger trg_raw_record_no_update before update on integration.raw_record
  for each statement execute function integration.block_mutation();
