-- =====================================================================
-- OmniSpace warehouse tables for the loader (contract v1.3, revision 1.3-rev1)
--
-- Supabase version of 001_warehouse.sql: same tables, plus RLS on and no grants to API roles.
-- Runs in the OmniSpace warehouse database, never in a store's own project.
-- Creates one schema, omnispace_wh. Additive and safe to run more than once.
-- Undo: drop schema omnispace_wh cascade;
--
-- Isolation: every table is keyed by org_code. The loader writes only the org_code of the
-- connection it is syncing and never takes org_code from a record.
-- Nothing here is granted to anon or authenticated; the loader connects with its own role.
-- =====================================================================

create schema if not exists omnispace_wh;
revoke all on schema omnispace_wh from public;

-- ---------- registered organizations ----------
create table if not exists omnispace_wh.organization (
  org_code     text primary key check (org_code ~ '^[A-Z]{2,10}$'),
  display_name text not null,
  active       boolean not null default true,
  created_at   timestamptz not null default now()
);
insert into omnispace_wh.organization (org_code, display_name) values
  ('KPOP', 'K-POP HAVEN PH'), ('ZPU', 'ZPU Computers PH'), ('PSG', 'ProSportsGear PH')
on conflict (org_code) do nothing;

-- ---------- sync bookkeeping ----------
create table if not exists omnispace_wh.sync_run (
  run_id         bigserial primary key,
  org_code       text not null references omnispace_wh.organization,
  kind           text not null default 'sync' check (kind in ('sync', 'replay_window', 'replay_raw', 'check')),
  started_at     timestamptz not null default now(),
  finished_at    timestamptz,
  status         text not null default 'running'
                 check (status in ('running', 'ok', 'attention', 'failed')),
  error          text,
  meta           jsonb,
  run_until      text,              -- the one updated_until used by every new batch of this run
  loader_version text not null
);

create table if not exists omnispace_wh.entity_support (
  org_code    text not null references omnispace_wh.organization,
  entity      text not null,
  supported   boolean not null,     -- from meta.supports (always true for the four core entities)
  implemented boolean not null default true,  -- false after HTTP 501 ENTITY_NOT_IMPLEMENTED
  updated_at  timestamptz not null default now(),
  primary key (org_code, entity)
);

-- Watermark and resumable cursor per org and entity.
create table if not exists omnispace_wh.sync_state (
  org_code        text not null references omnispace_wh.organization,
  entity          text not null,
  watermark       text,             -- updated_until of the last completed batch (ts_utc text)
  open_batch_id   bigint,           -- an interrupted batch to resume, or null
  open_since      text,             -- the request's updated_since for the next page
  open_after_key  text,
  open_until      text,
  updated_at      timestamptz not null default now(),
  primary key (org_code, entity)
);

create table if not exists omnispace_wh.sync_batch (
  batch_id      bigserial primary key,
  run_id        bigint not null references omnispace_wh.sync_run,
  org_code      text not null references omnispace_wh.organization,
  entity        text not null,
  updated_since text not null,
  updated_until text,
  status        text not null default 'running'
                check (status in ('running', 'ok', 'failed', 'not_implemented', 'unsupported')),
  pages         integer not null default 0,
  received      integer not null default 0,
  inserted      integer not null default 0,
  updated       integer not null default 0,
  unchanged     integer not null default 0,
  stale         integer not null default 0,   -- older than the stored version: ignored
  tombstones    integer not null default 0,
  quarantined   integer not null default 0,
  error         text,
  started_at    timestamptz not null default now(),
  finished_at   timestamptz
);
create index if not exists sync_batch_org_entity on omnispace_wh.sync_batch (org_code, entity, batch_id);

-- Every page exactly as received, for audit and offline replay.
create table if not exists omnispace_wh.raw_page (
  page_id     bigserial primary key,
  batch_id    bigint not null references omnispace_wh.sync_batch,
  org_code    text not null references omnispace_wh.organization,
  entity      text not null,
  page_no     integer not null,
  request     jsonb not null,
  envelope    jsonb not null,
  page_errors text[] not null default '{}',
  received_at timestamptz not null default now()
);
create index if not exists raw_page_org on omnispace_wh.raw_page (org_code, entity, page_id);

-- Records that failed the contract. Valid records of the same page still load.
create table if not exists omnispace_wh.quarantine (
  q_id              bigserial primary key,
  org_code          text not null references omnispace_wh.organization,
  entity            text not null,
  record_key        text,
  source_updated_at text,
  reasons           text[] not null,
  record            jsonb not null,
  record_md5        text not null,
  batch_id          bigint references omnispace_wh.sync_batch,
  first_seen_at     timestamptz not null default now(),
  last_seen_at      timestamptz not null default now(),
  times_seen        integer not null default 1,
  resolved          boolean not null default false
);
create unique index if not exists quarantine_dedupe
  on omnispace_wh.quarantine (org_code, entity, coalesce(record_key, ''), record_md5);

-- ---------- the seven entities ----------
create table if not exists omnispace_wh.order_line (
  org_code             text not null references omnispace_wh.organization,
  source_order_line_id text not null,
  source_order_id      text not null,
  line_no              integer not null,
  order_ts             timestamptz not null,
  sales_date           date not null,        -- Manila date of order_ts
  order_status         text not null,
  source_status        text,
  channel_type         text,                 -- as sent; v_sales_line shows null/other as Unmapped
  platform             text,
  region               text,
  province             text,
  city                 text,
  payment_method       text,
  customer_ref         text,
  source_product_id    text not null,
  product_identity     text not null default 'known',
  quantity             integer not null,
  unit_price           numeric(14,2) not null,
  discount_amount      numeric(14,2) not null,
  discount_basis       text not null,
  tax_amount           numeric(14,2) not null,
  shipping_fee         numeric(14,2) not null,
  unit_cost            numeric(14,2),        -- null = not tracked, never 0
  cost_basis           text not null,
  currency_code        text not null,
  is_deleted           boolean not null default false,
  source_updated_at    timestamptz not null,
  record               jsonb not null,
  batch_id             bigint,
  loaded_at            timestamptz not null default now(),
  primary key (org_code, source_order_line_id)
);
create index if not exists order_line_sales_date on omnispace_wh.order_line (org_code, sales_date);

create table if not exists omnispace_wh.return_line (
  org_code              text not null references omnispace_wh.organization,
  source_return_line_id text not null,
  source_return_id      text not null,
  source_order_id       text not null,
  source_order_line_id  text not null,
  source_product_id     text not null,
  return_quantity       integer not null,
  refund_amount         numeric(14,2) not null,
  tax_refunded          numeric(14,2) not null,
  reason                text,
  restocked             boolean,
  returned_at           timestamptz not null,
  returned_date         date not null,
  channel_type          text,
  currency_code         text not null,
  is_deleted            boolean not null default false,
  source_updated_at     timestamptz not null,
  record                jsonb not null,
  batch_id              bigint,
  loaded_at             timestamptz not null default now(),
  primary key (org_code, source_return_line_id)
);

create table if not exists omnispace_wh.product (
  org_code          text not null references omnispace_wh.organization,
  source_product_id text not null,
  product_name      text not null,
  sku               text,
  category          text,
  subcategory       text,
  brand             text,
  list_price        numeric(14,2) not null,
  unit_cost         numeric(14,2),
  cost_basis        text not null,
  is_active         boolean not null,
  is_deleted        boolean not null default false,
  source_updated_at timestamptz not null,
  record            jsonb not null,
  batch_id          bigint,
  loaded_at         timestamptz not null default now(),
  primary key (org_code, source_product_id)
);

create table if not exists omnispace_wh.inventory_snapshot (
  org_code          text not null references omnispace_wh.organization,
  snapshot_date     date not null,
  source_product_id text not null,
  quantity_on_hand  integer not null,
  quantity_reserved integer,
  reorder_level     integer,
  unit_cost         numeric(14,2),
  cost_basis        text not null,
  currency_code     text not null,
  is_deleted        boolean not null default false,
  source_updated_at timestamptz not null,
  record            jsonb not null,
  batch_id          bigint,
  loaded_at         timestamptz not null default now(),
  primary key (org_code, snapshot_date, source_product_id)
);

create table if not exists omnispace_wh.expense (
  org_code          text not null references omnispace_wh.organization,
  source_expense_id text not null,
  expense_date      date not null,
  category          text not null,
  description       text,
  amount            numeric(14,2) not null,
  tax_amount        numeric(14,2) not null,
  currency_code     text not null,
  is_deleted        boolean not null default false,
  source_updated_at timestamptz not null,
  record            jsonb not null,
  batch_id          bigint,
  loaded_at         timestamptz not null default now(),
  primary key (org_code, source_expense_id)
);

create table if not exists omnispace_wh.target (
  org_code          text not null references omnispace_wh.organization,
  source_target_id  text not null,
  target_month      date not null,
  metric            text not null,
  target_amount     numeric(14,2) not null,
  currency_code     text not null,
  is_deleted        boolean not null default false,
  source_updated_at timestamptz not null,
  record            jsonb not null,
  batch_id          bigint,
  loaded_at         timestamptz not null default now(),
  primary key (org_code, source_target_id)
);

create table if not exists omnispace_wh.control_total (
  org_code          text not null references omnispace_wh.organization,
  control_date      date not null,
  order_lines       integer not null,
  net_sales         numeric(14,2) not null,
  is_deleted        boolean not null default false,
  source_updated_at timestamptz not null,
  record            jsonb not null,
  batch_id          bigint,
  loaded_at         timestamptz not null default now(),
  primary key (org_code, control_date)
);

-- ---------- reconciliation ----------
create table if not exists omnispace_wh.reconciliation (
  org_code          text not null references omnispace_wh.organization,
  control_date      date not null,
  status            text not null check (status in ('ok', 'mismatch', 'no_control_total')),
  source_lines      integer,
  source_net_sales  numeric(14,2),
  wh_lines          integer not null,
  wh_net_sales      numeric(14,2) not null,
  net_diff          numeric(14,2),         -- warehouse minus source
  quarantined_lines integer not null default 0,
  run_id            bigint references omnispace_wh.sync_run,
  checked_at        timestamptz not null default now(),
  primary key (org_code, control_date)
);
create table if not exists omnispace_wh.reconciliation_history (
  like omnispace_wh.reconciliation,
  hist_id bigserial primary key
);

-- ---------- reporting views ----------
create or replace view omnispace_wh.v_sales_line with (security_invoker = true) as
select l.org_code, l.source_order_id, l.source_order_line_id, l.sales_date, l.order_ts, l.order_status,
       case when l.channel_type in ('Online', 'Walk-in') then l.channel_type else 'Unmapped' end as channel,
       l.source_product_id, l.product_identity, l.quantity, l.unit_price, l.discount_amount, l.discount_basis,
       l.tax_amount, l.shipping_fee, l.cost_basis,
       l.quantity * l.unit_price                     as gross_sales,
       l.quantity * l.unit_price - l.discount_amount as net_sales,
       case when l.cost_basis = 'not_tracked' then null else l.quantity * l.unit_cost end as cost,
       l.record
from omnispace_wh.order_line l
where not l.is_deleted;

create or replace view omnispace_wh.v_daily_net_sales with (security_invoker = true) as
select org_code, sales_date, count(*) as order_lines, sum(net_sales) as net_sales,
       bool_or(discount_basis = 'not_tracked') as includes_before_discount_estimate
from omnispace_wh.v_sales_line
where order_status = 'Completed'
group by org_code, sales_date;


-- ---------- Supabase hardening: nothing reachable through the Data API ----------
-- omnispace_wh is not in the exposed schemas; on top of that, RLS is on with no policies and API roles get nothing.
do $$
declare t record;
begin
  for t in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'omnispace_wh' and c.relkind = 'r' loop
    execute format('alter table omnispace_wh.%I enable row level security', t.relname);
  end loop;
end $$;
revoke all on schema omnispace_wh from public, anon, authenticated;
revoke all on all tables in schema omnispace_wh from public, anon, authenticated;
revoke all on all sequences in schema omnispace_wh from public, anon, authenticated;
revoke all on all functions in schema omnispace_wh from public, anon, authenticated;
