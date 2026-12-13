-- Milestone 4 / migration 22: conformed and snowflaked dimensions (System Documentation 18.2-18.5, 20.2, 20.4).
-- Grain and model decisions come from the owner's System Documentation (sections 18 and 22.4), which closes D1, D2
-- and D10 as written there. Where contract v1.3 (the approved data contract) differs from section 20, v1.3 wins:
--   * order status has four values, Processing included (v1.3); sales measures count Completed only (20.7)
--   * a missing or unknown channel loads under an Unmapped channel member (v1.3 channel_type note and 7.4)
-- Rules from 22.4: surrogate keys are stable (merge on business key, never truncate and reload); Type 1 history;
-- every snowflake has an Unknown (or Unmapped) member so no fact key is ever empty.

-- ---------------------------------------------------------------- organization (conformed)
-- org.organization (M1) is the organization dimension; this view gives it its warehouse name. org_key is shared.
create view core.dim_organization with (security_invoker = true) as
  select org_key, org_code, org_name, industry, hq_city, is_active from org.organization;

-- ---------------------------------------------------------------- date (2024 to 2028)
create table core.dim_date (
  date_key     int primary key check (date_key between 20240101 and 20281231),
  full_date    date not null unique,
  year         smallint not null,
  quarter      smallint not null check (quarter between 1 and 4),
  month        smallint not null check (month between 1 and 12),
  month_name   text not null,
  year_quarter text not null,
  year_month   text not null,
  iso_week     smallint not null check (iso_week between 1 and 53),
  day          smallint not null check (day between 1 and 31),
  day_of_week  smallint not null check (day_of_week between 1 and 7),
  day_name     text not null,
  is_weekend   boolean not null,
  constraint dim_date_key_matches check (date_key = to_char(full_date, 'YYYYMMDD')::int)
);
insert into core.dim_date
select to_char(d, 'YYYYMMDD')::int, d, extract(year from d), extract(quarter from d), extract(month from d),
       trim(to_char(d, 'FMMonth')), to_char(d, 'YYYY') || '-Q' || extract(quarter from d), to_char(d, 'YYYY-MM'),
       extract(week from d), extract(day from d), extract(isodow from d), trim(to_char(d, 'FMDay')),
       extract(isodow from d) in (6, 7)
from generate_series(date '2024-01-01', date '2028-12-31', interval '1 day') g(d);

-- ---------------------------------------------------------------- flat dimensions
create table core.dim_order_status (
  status_key  smallint generated always as identity primary key,
  status_name text not null unique check (status_name in ('Pending','Processing','Completed','Cancelled'))
);
insert into core.dim_order_status (status_name) values ('Pending'), ('Processing'), ('Completed'), ('Cancelled');

create table core.dim_channel (
  channel_key  smallint generated always as identity primary key,
  channel_type text not null check (channel_type in ('Walk-in','Online','Unmapped')),
  platform     text not null check (length(btrim(platform)) between 1 and 64),
  unique (channel_type, platform)
);
insert into core.dim_channel (channel_type, platform) values ('Walk-in','Store'), ('Online','Website'), ('Unmapped','Unmapped');

create table core.dim_customer (
  customer_key       bigint generated always as identity primary key,
  org_key            smallint not null references org.organization (org_key) on delete restrict,
  source_customer_id text collate "C" not null check (length(source_customer_id) between 1 and 64),
  segment            text,
  first_order_date   date,
  is_unknown_member  boolean not null default false,
  unique (org_key, source_customer_id),
  constraint dim_customer_unknown_code check (is_unknown_member = (source_customer_id = '__UNKNOWN__'))
);
comment on table core.dim_customer is
  'Anonymous customers only: source_customer_id is the organization''s pseudonymous customer_ref. No names, e-mails or '
  'phones ever. One Unknown member per organization (source_customer_id = __UNKNOWN__) for sales without a customer.';

-- ---------------------------------------------------------------- product snowflake
create table core.dim_department (
  department_key  smallint generated always as identity primary key,
  department_name text not null unique check (length(btrim(department_name)) between 1 and 80)
);
insert into core.dim_department (department_name) values ('Sports'), ('K-pop Merchandise'), ('Computers and Electronics'), ('Unmapped');

create table core.dim_category (
  category_key   int generated always as identity primary key,
  org_key        smallint not null references org.organization (org_key) on delete restrict,
  department_key smallint not null references core.dim_department (department_key) on delete restrict,
  category_name  text not null check (length(btrim(category_name)) between 1 and 120),
  unique (org_key, category_name)
);
create index dim_category_department_idx on core.dim_category (department_key);

create table core.dim_subcategory (
  subcategory_key  int generated always as identity primary key,
  category_key     int not null references core.dim_category (category_key) on delete restrict,
  subcategory_name text not null check (length(btrim(subcategory_name)) between 1 and 120),
  unique (category_key, subcategory_name)
);

create table core.dim_brand (
  brand_key  int generated always as identity primary key,
  brand_name text not null unique check (length(btrim(brand_name)) between 1 and 120)
);
insert into core.dim_brand (brand_name) values ('Unknown');

create table core.dim_product (
  product_key        bigint generated always as identity primary key,
  org_key            smallint not null references org.organization (org_key) on delete restrict,
  source_product_id  text collate "C" not null check (length(source_product_id) between 1 and 64),
  sku                text,
  product_name       text not null check (length(btrim(product_name)) between 1 and 300),
  subcategory_key    int not null references core.dim_subcategory (subcategory_key) on delete restrict,
  brand_key          int not null references core.dim_brand (brand_key) on delete restrict,
  source_category    text,            -- label exactly as the organization sent it (re-resolved when the map changes)
  source_subcategory text,
  list_price         numeric(14,2) check (list_price >= 0),
  unit_cost          numeric(14,2) check (unit_cost >= 0),
  cost_basis         text check (cost_basis in ('at_sale','standard','not_tracked')),
  is_active          boolean not null default true,
  is_placeholder     boolean not null default false,   -- created from a sale/return before the product record arrived
  source_updated_at  timestamptz,
  updated_at         timestamptz not null default now(),
  unique (org_key, source_product_id),
  constraint dim_product_cost_basis check (cost_basis is distinct from 'not_tracked' or unit_cost is null)
);
create index dim_product_subcategory_idx on core.dim_product (subcategory_key);
create index dim_product_brand_idx       on core.dim_product (brand_key);
create trigger trg_touch_updated_at before update on core.dim_product
  for each row execute function app.touch_updated_at();

-- Organization category label -> warehouse category (maintained by the Super Admin). Unmapped labels are not in here.
create table core.category_map (
  org_key         smallint not null references org.organization (org_key) on delete restrict,
  source_category text not null check (length(btrim(source_category)) between 1 and 120),
  category_key    int not null references core.dim_category (category_key) on delete restrict,
  updated_at      timestamptz not null default now(),
  primary key (org_key, source_category)
);
create index category_map_category_idx on core.category_map (category_key);

-- ---------------------------------------------------------------- location snowflake
create table core.dim_region (
  region_key  smallint generated always as identity primary key,
  region_name text not null unique check (length(btrim(region_name)) between 1 and 120)
);
create table core.dim_province (
  province_key  int generated always as identity primary key,
  region_key    smallint not null references core.dim_region (region_key) on delete restrict,
  province_name text not null check (length(btrim(province_name)) between 1 and 120),
  unique (region_key, province_name)
);
create table core.dim_city (
  city_key     int generated always as identity primary key,
  province_key int not null references core.dim_province (province_key) on delete restrict,
  city_name    text not null check (length(btrim(city_name)) between 1 and 120),
  unique (province_key, city_name)
);
insert into core.dim_region (region_name) values ('Unknown');
insert into core.dim_province (region_key, province_name) select region_key, 'Unknown' from core.dim_region where region_name = 'Unknown';
insert into core.dim_city (province_key, city_name)
  select p.province_key, 'Unknown' from core.dim_province p join core.dim_region r using (region_key)
  where r.region_name = 'Unknown' and p.province_name = 'Unknown';

-- ---------------------------------------------------------------- payment snowflake
create table core.dim_payment_type (
  payment_type_key smallint generated always as identity primary key,
  type_name        text not null unique check (type_name in ('Cash','Card','E-wallet','Bank Transfer','Unknown'))
);
insert into core.dim_payment_type (type_name) values ('Cash'), ('Card'), ('E-wallet'), ('Bank Transfer'), ('Unknown');
create table core.dim_payment_method (
  payment_method_key smallint generated always as identity primary key,
  payment_type_key   smallint not null references core.dim_payment_type (payment_type_key) on delete restrict,
  method_name        text not null unique check (length(btrim(method_name)) between 1 and 80)
);
create index dim_payment_method_type_idx on core.dim_payment_method (payment_type_key);
-- Only the Unknown member is seeded. Methods the organizations send are added under type Unknown and flagged for the
-- Super Admin to classify; no payment taxonomy is invented here.
insert into core.dim_payment_method (payment_type_key, method_name)
  select payment_type_key, 'Unknown' from core.dim_payment_type where type_name = 'Unknown';

-- ---------------------------------------------------------------- expense snowflake
create table core.dim_expense_group (
  expense_group_key smallint generated always as identity primary key,
  group_name        text not null unique check (group_name in ('Operations','People','Marketing','Logistics','Other','Unmapped'))
);
insert into core.dim_expense_group (group_name) values ('Operations'), ('People'), ('Marketing'), ('Logistics'), ('Other'), ('Unmapped');
create table core.dim_expense_category (
  expense_category_key smallint generated always as identity primary key,
  expense_group_key    smallint not null references core.dim_expense_group (expense_group_key) on delete restrict,
  category_name        text not null unique check (length(btrim(category_name)) between 1 and 120)
);
create index dim_expense_category_group_idx on core.dim_expense_category (expense_group_key);
insert into core.dim_expense_category (expense_group_key, category_name)
  select expense_group_key, 'Unmapped' from core.dim_expense_group where group_name = 'Unmapped';

-- ---------------------------------------------------------------- FX (20.4). PHP is always 1 and is never stored.
create table core.fx_rate (
  rate_date     date not null,
  currency_code char(3) not null check (currency_code ~ '^[A-Z]{3}$' and currency_code <> 'PHP'),
  php_per_unit  numeric(18,6) not null check (php_per_unit > 0),
  source        text not null check (source in ('manual','imported','placeholder')),
  updated_at    timestamptz not null default now(),
  primary key (currency_code, rate_date)
);

-- ---------------------------------------------------------------- per-organization Unknown / Unmapped members
-- Called for every organization (now and whenever one is added) so facts never need an empty key.
create function core.ensure_org_members(p_org_key smallint) returns void
language plpgsql security definer set search_path = '' as $$
declare v_cat int;
begin
  insert into core.dim_customer (org_key, source_customer_id, is_unknown_member)
  values (p_org_key, '__UNKNOWN__', true) on conflict (org_key, source_customer_id) do nothing;
  insert into core.dim_category (org_key, department_key, category_name)
  select p_org_key, department_key, 'Unmapped' from core.dim_department where department_name = 'Unmapped'
  on conflict (org_key, category_name) do nothing;
  select category_key into v_cat from core.dim_category where org_key = p_org_key and category_name = 'Unmapped';
  insert into core.dim_subcategory (category_key, subcategory_name) values (v_cat, 'Unknown')
  on conflict (category_key, subcategory_name) do nothing;
end $$;
revoke all on function core.ensure_org_members(smallint) from public, anon, authenticated;

create function core.trg_org_members() returns trigger language plpgsql security definer set search_path = '' as $$
begin perform core.ensure_org_members(new.org_key); return new; end $$;
revoke all on function core.trg_org_members() from public, anon, authenticated;
create trigger trg_org_members after insert on org.organization
  for each row execute function core.trg_org_members();
select core.ensure_org_members(org_key) from org.organization;
