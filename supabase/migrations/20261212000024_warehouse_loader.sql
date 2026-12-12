-- Milestone 4 / migration 24: the warehouse loader (System Documentation 7.3, 7.4, 22.4, 22.6).
-- One entry point for the sync runner: integration.load_page(batch_id, page). For each record of a contract v1.3 page:
--   validate -> write raw_record -> merge dimensions -> upsert the fact on its grain key -> or quarantine with reasons.
-- Valid rows load even when others in the page are rejected. Every record runs in its own subtransaction, so a bad
-- record can never leave half-written rows. Rules:
--   * Idempotent: replaying a page changes nothing (facts upsert on grain keys, dimensions merge on business keys).
--   * Corrections: a record replaces the stored one only if its source_updated_at is the same or newer (7.4).
--   * Tombstones (is_deleted = true) remove the fact (sales, returns) or deactivate the product. Never a hard delete
--     of a dimension row, because facts point at it.
--   * Unmapped categories, channels, payment methods and locations load under Unknown/Unmapped members (7.4).
--   * A return whose original sale line is not in the warehouse is quarantined (22.6 Order match).
--   * Cost: NULL when not tracked (D22). With setting require_unit_cost = true such lines are quarantined instead.
-- Callable only by omnispace_worker. Runs as the owner (SECURITY DEFINER) with an empty search_path.

-- ---------------------------------------------------------------- small typed helpers
create function integration._money_ok(v jsonb) returns boolean language sql immutable set search_path = '' as $$
  select jsonb_typeof(v) = 'string' and (v #>> '{}') ~ '^\d{1,12}\.\d{2}$' $$;
create function integration._id_ok(v jsonb) returns boolean language sql immutable set search_path = '' as $$
  select jsonb_typeof(v) = 'string' and length(v #>> '{}') between 1 and 64 and (v #>> '{}') = btrim(v #>> '{}') $$;
create function integration._ts_ok(v jsonb) returns boolean language plpgsql immutable set search_path = '' as $$
begin
  if jsonb_typeof(v) <> 'string' or (v #>> '{}') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$' then return false; end if;
  perform (v #>> '{}')::timestamptz; return true;
exception when others then return false;
end $$;
create function integration._date_ok(v jsonb) returns boolean language plpgsql immutable set search_path = '' as $$
begin
  if jsonb_typeof(v) <> 'string' or (v #>> '{}') !~ '^\d{4}-\d{2}-\d{2}$' then return false; end if;
  perform (v #>> '{}')::date; return true;
exception when others then return false;
end $$;
create function integration._int_ok(v jsonb, lo bigint) returns boolean language sql immutable set search_path = '' as $$
  select jsonb_typeof(v) = 'number' and (v #>> '{}') ~ '^-?\d{1,9}$' and (v #>> '{}')::bigint >= lo $$;
create function integration._text_or_null(v jsonb) returns text language sql immutable set search_path = '' as $$
  select case when v is null or jsonb_typeof(v) = 'null' then null else nullif(btrim(v #>> '{}'), '') end $$;
create function integration._manila_date(ts timestamptz) returns date language sql immutable set search_path = '' as $$
  select (ts at time zone 'Asia/Manila')::date $$;
create function integration._date_key(d date) returns int language plpgsql stable set search_path = '' as $$
declare k int := to_char(d, 'YYYYMMDD')::int;
begin
  if not exists (select 1 from core.dim_date where date_key = k) then
    raise exception 'DATE_OUT_OF_RANGE' using errcode = 'OS001';
  end if;
  return k;
end $$;

-- Rate of the date, else the latest earlier rate (20.9). PHP is always 1.
create function integration._fx(p_currency text, p_date date) returns numeric language plpgsql stable set search_path = '' as $$
declare r numeric;
begin
  if p_currency = 'PHP' then return 1; end if;
  select php_per_unit into r from core.fx_rate where currency_code = p_currency and rate_date <= p_date
   order by rate_date desc limit 1;
  if r is null then raise exception 'FX_RATE_MISSING' using errcode = 'OS001'; end if;
  return r;
end $$;

-- ---------------------------------------------------------------- dimension lookups (merge on business key)
create function integration._product_key(p_org smallint, p_source_product_id text, p_placeholder_name text)
returns bigint language plpgsql set search_path = '' as $$
declare k bigint; v_sub int;
begin
  select product_key into k from core.dim_product where org_key = p_org and source_product_id = p_source_product_id;
  if k is not null then return k; end if;
  -- Late-arriving product (or the adapter's deleted-product placeholder): an inactive placeholder member under the
  -- organization's Unmapped category. The product record, when it arrives, overwrites it.
  select s.subcategory_key into v_sub from core.dim_subcategory s join core.dim_category c using (category_key)
   where c.org_key = p_org and c.category_name = 'Unmapped' and s.subcategory_name = 'Unknown';
  insert into core.dim_product (org_key, source_product_id, product_name, subcategory_key, brand_key, is_active, is_placeholder)
  values (p_org, p_source_product_id, coalesce(p_placeholder_name, 'Unknown product ' || p_source_product_id), v_sub,
          (select brand_key from core.dim_brand where brand_name = 'Unknown'), false, true)
  on conflict (org_key, source_product_id) do nothing
  returning product_key into k;
  if k is null then
    select product_key into k from core.dim_product where org_key = p_org and source_product_id = p_source_product_id;
  end if;
  return k;
end $$;

create function integration._channel_key(p_type text, p_platform text) returns smallint language plpgsql set search_path = '' as $$
declare t text; p text; k smallint;
begin
  t := case when p_type in ('Walk-in','Online') then p_type else 'Unmapped' end;
  p := case when t = 'Unmapped' then 'Unmapped'
            else coalesce(nullif(btrim(p_platform), ''), case t when 'Walk-in' then 'Store' else 'Website' end) end;
  select channel_key into k from core.dim_channel where channel_type = t and platform = p;
  if k is null then
    insert into core.dim_channel (channel_type, platform) values (t, left(p, 64))
    on conflict (channel_type, platform) do nothing returning channel_key into k;
    if k is null then select channel_key into k from core.dim_channel where channel_type = t and platform = left(p, 64); end if;
  end if;
  return k;
end $$;

create function integration._customer_key(p_org smallint, p_ref text, p_completed_on date) returns bigint
language plpgsql set search_path = '' as $$
declare k bigint;
begin
  if p_ref is null then
    select customer_key into k from core.dim_customer where org_key = p_org and is_unknown_member;
    return k;
  end if;
  insert into core.dim_customer (org_key, source_customer_id, first_order_date)
  values (p_org, left(p_ref, 64), p_completed_on)
  on conflict (org_key, source_customer_id) do update
    set first_order_date = least(core.dim_customer.first_order_date, excluded.first_order_date)
  returning customer_key into k;
  return k;
end $$;

create function integration._city_key(p_region text, p_province text, p_city text) returns int
language plpgsql set search_path = '' as $$
declare r smallint; p int; c int;
begin
  insert into core.dim_region (region_name) values (coalesce(left(p_region, 120), 'Unknown'))
  on conflict (region_name) do nothing;
  select region_key into r from core.dim_region where region_name = coalesce(left(p_region, 120), 'Unknown');
  insert into core.dim_province (region_key, province_name) values (r, coalesce(left(p_province, 120), 'Unknown'))
  on conflict (region_key, province_name) do nothing;
  select province_key into p from core.dim_province where region_key = r and province_name = coalesce(left(p_province, 120), 'Unknown');
  insert into core.dim_city (province_key, city_name) values (p, coalesce(left(p_city, 120), 'Unknown'))
  on conflict (province_key, city_name) do nothing;
  select city_key into c from core.dim_city where province_key = p and city_name = coalesce(left(p_city, 120), 'Unknown');
  return c;
end $$;

create function integration._payment_method_key(p_method text) returns smallint language plpgsql set search_path = '' as $$
declare k smallint;
begin
  insert into core.dim_payment_method (payment_type_key, method_name)
  select payment_type_key, coalesce(left(p_method, 80), 'Unknown') from core.dim_payment_type where type_name = 'Unknown'
  on conflict (method_name) do nothing;
  select payment_method_key into k from core.dim_payment_method where method_name = coalesce(left(p_method, 80), 'Unknown');
  return k;
end $$;

create function integration._mark_changed(p_org smallint, p_fact text, p_date_key int) returns void
language sql set search_path = '' as $$
  insert into integration.changed_date (org_key, fact, date_key) values (p_org, p_fact, p_date_key)
  on conflict (org_key, fact, date_key) do update set marked_at = now() $$;

-- ---------------------------------------------------------------- validation (contract v1.3 shapes)
-- Returns the list of reason codes; empty = valid. Never raises.
create function integration._validate(p_entity text, r jsonb, p_org_code text, p_require_cost boolean) returns text[]
language plpgsql stable set search_path = '' as $$
declare e text[] := '{}'; del boolean := coalesce((r ->> 'is_deleted')::boolean, false);
begin
  if jsonb_typeof(r) <> 'object' then return array['NOT_AN_OBJECT']; end if;
  if r ? 'organization_code' and r ->> 'organization_code' is distinct from p_org_code then e := array_append(e, 'ORG_MISMATCH'); end if;
  if not integration._ts_ok(r -> 'source_updated_at') then e := array_append(e, 'BAD_SOURCE_UPDATED_AT'); end if;

  if p_entity = 'order_lines' then
    if not integration._id_ok(r -> 'source_order_id')      then e := array_append(e, 'BAD_SOURCE_ORDER_ID'); end if;
    if not integration._id_ok(r -> 'source_order_line_id') then e := array_append(e, 'BAD_SOURCE_ORDER_LINE_ID'); end if;
    if not integration._int_ok(r -> 'line_no', 1)          then e := array_append(e, 'BAD_LINE_NO'); end if;
    if del then return e; end if;
    if not integration._ts_ok(r -> 'order_ts') then e := array_append(e, 'BAD_ORDER_TS');
    elsif (r ->> 'order_ts')::timestamptz > now() + interval '5 minutes' then e := array_append(e, 'FUTURE_DATE'); end if;
    if coalesce(r ->> 'order_status', '') not in ('Pending','Processing','Completed','Cancelled') then e := array_append(e, 'BAD_ORDER_STATUS'); end if;
    if not integration._id_ok(r -> 'source_product_id') then e := array_append(e, 'BAD_SOURCE_PRODUCT_ID'); end if;
    if not integration._int_ok(r -> 'quantity', 1) then e := array_append(e, 'BAD_QUANTITY'); end if;
    if not integration._money_ok(r -> 'unit_price')      then e := array_append(e, 'BAD_UNIT_PRICE'); end if;
    if not integration._money_ok(r -> 'discount_amount') then e := array_append(e, 'BAD_DISCOUNT_AMOUNT'); end if;
    if not integration._money_ok(r -> 'tax_amount')      then e := array_append(e, 'BAD_TAX_AMOUNT'); end if;
    if not integration._money_ok(r -> 'shipping_fee')    then e := array_append(e, 'BAD_SHIPPING_FEE'); end if;
    if coalesce(r ->> 'discount_basis', '') not in ('tracked','not_tracked') then e := array_append(e, 'BAD_DISCOUNT_BASIS'); end if;
    if coalesce(r ->> 'product_identity', 'known') not in ('known','deleted_or_unknown') then e := array_append(e, 'BAD_PRODUCT_IDENTITY'); end if;
    if coalesce(r ->> 'currency_code', '') !~ '^[A-Z]{3}$' then e := array_append(e, 'BAD_CURRENCY'); end if;
    if coalesce(r ->> 'cost_basis', '') not in ('at_sale','standard','not_tracked') then e := array_append(e, 'BAD_COST_BASIS');
    elsif (r ->> 'cost_basis' = 'not_tracked') <> (r -> 'unit_cost' is null or jsonb_typeof(r -> 'unit_cost') = 'null') then
      e := array_append(e, 'COST_BASIS_MISMATCH');
    elsif r ->> 'cost_basis' <> 'not_tracked' and not integration._money_ok(r -> 'unit_cost') then e := array_append(e, 'BAD_UNIT_COST');
    elsif r ->> 'cost_basis' = 'not_tracked' and p_require_cost then e := array_append(e, 'COST_REQUIRED'); end if;
    if integration._int_ok(r -> 'quantity', 1) and integration._money_ok(r -> 'unit_price') and integration._money_ok(r -> 'discount_amount')
       and (r ->> 'quantity')::int * (r ->> 'unit_price')::numeric < (r ->> 'discount_amount')::numeric then
      e := array_append(e, 'NEGATIVE_NET');
    end if;

  elsif p_entity = 'returns' then
    if not integration._id_ok(r -> 'source_return_id')      then e := array_append(e, 'BAD_SOURCE_RETURN_ID'); end if;
    if not integration._id_ok(r -> 'source_return_line_id') then e := array_append(e, 'BAD_SOURCE_RETURN_LINE_ID'); end if;
    if del then return e; end if;
    if not integration._id_ok(r -> 'source_order_id')      then e := array_append(e, 'BAD_SOURCE_ORDER_ID'); end if;
    if not integration._id_ok(r -> 'source_order_line_id') then e := array_append(e, 'BAD_SOURCE_ORDER_LINE_ID'); end if;
    if not integration._id_ok(r -> 'source_product_id')    then e := array_append(e, 'BAD_SOURCE_PRODUCT_ID'); end if;
    if not integration._int_ok(r -> 'return_quantity', 1)  then e := array_append(e, 'BAD_RETURN_QUANTITY'); end if;
    if not integration._money_ok(r -> 'refund_amount')     then e := array_append(e, 'BAD_REFUND_AMOUNT'); end if;
    if not integration._money_ok(r -> 'tax_refunded')      then e := array_append(e, 'BAD_TAX_REFUNDED'); end if;
    if not integration._ts_ok(r -> 'returned_at') then e := array_append(e, 'BAD_RETURNED_AT');
    elsif (r ->> 'returned_at')::timestamptz > now() + interval '5 minutes' then e := array_append(e, 'FUTURE_DATE'); end if;
    if coalesce(r ->> 'currency_code', '') !~ '^[A-Z]{3}$' then e := array_append(e, 'BAD_CURRENCY'); end if;

  elsif p_entity = 'products' then
    if not integration._id_ok(r -> 'source_product_id') then e := array_append(e, 'BAD_SOURCE_PRODUCT_ID'); end if;
    if del then return e; end if;
    if coalesce(btrim(r ->> 'product_name'), '') = '' then e := array_append(e, 'BAD_PRODUCT_NAME'); end if;
    if not integration._money_ok(r -> 'list_price') then e := array_append(e, 'BAD_LIST_PRICE'); end if;
    if jsonb_typeof(r -> 'is_active') is distinct from 'boolean' then e := array_append(e, 'BAD_IS_ACTIVE'); end if;
    if coalesce(r ->> 'cost_basis', '') not in ('at_sale','standard','not_tracked') then e := array_append(e, 'BAD_COST_BASIS');
    elsif (r ->> 'cost_basis' = 'not_tracked') <> (r -> 'unit_cost' is null or jsonb_typeof(r -> 'unit_cost') = 'null') then
      e := array_append(e, 'COST_BASIS_MISMATCH');
    elsif r ->> 'cost_basis' <> 'not_tracked' and not integration._money_ok(r -> 'unit_cost') then e := array_append(e, 'BAD_UNIT_COST'); end if;

  elsif p_entity = 'inventory_snapshots' then
    if not integration._date_ok(r -> 'snapshot_date')   then e := array_append(e, 'BAD_SNAPSHOT_DATE'); end if;
    if not integration._id_ok(r -> 'source_product_id') then e := array_append(e, 'BAD_SOURCE_PRODUCT_ID'); end if;
    if jsonb_typeof(r -> 'quantity_on_hand') is distinct from 'number' or (r ->> 'quantity_on_hand') !~ '^-?\d{1,9}$' then
      e := array_append(e, 'BAD_QUANTITY_ON_HAND'); end if;
    if r -> 'quantity_reserved' is not null and jsonb_typeof(r -> 'quantity_reserved') <> 'null'
       and not integration._int_ok(r -> 'quantity_reserved', 0) then e := array_append(e, 'BAD_QUANTITY_RESERVED'); end if;
    if r -> 'reorder_level' is not null and jsonb_typeof(r -> 'reorder_level') <> 'null'
       and not integration._int_ok(r -> 'reorder_level', 0) then e := array_append(e, 'BAD_REORDER_LEVEL'); end if;
    if coalesce(r ->> 'currency_code', '') !~ '^[A-Z]{3}$' then e := array_append(e, 'BAD_CURRENCY'); end if;
    if coalesce(r ->> 'cost_basis', '') not in ('at_sale','standard','not_tracked') then e := array_append(e, 'BAD_COST_BASIS');
    elsif (r ->> 'cost_basis' = 'not_tracked') <> (r -> 'unit_cost' is null or jsonb_typeof(r -> 'unit_cost') = 'null') then
      e := array_append(e, 'COST_BASIS_MISMATCH');
    elsif r ->> 'cost_basis' <> 'not_tracked' and not integration._money_ok(r -> 'unit_cost') then e := array_append(e, 'BAD_UNIT_COST'); end if;

  elsif p_entity = 'expenses' then
    if not integration._id_ok(r -> 'source_expense_id') then e := array_append(e, 'BAD_SOURCE_EXPENSE_ID'); end if;
    if not integration._date_ok(r -> 'expense_date')    then e := array_append(e, 'BAD_EXPENSE_DATE'); end if;
    if coalesce(btrim(r ->> 'category'), '') = ''       then e := array_append(e, 'BAD_CATEGORY'); end if;
    if not integration._money_ok(r -> 'amount')         then e := array_append(e, 'BAD_AMOUNT'); end if;
    if not integration._money_ok(r -> 'tax_amount')     then e := array_append(e, 'BAD_TAX_AMOUNT'); end if;
    if coalesce(r ->> 'currency_code', '') !~ '^[A-Z]{3}$' then e := array_append(e, 'BAD_CURRENCY'); end if;

  elsif p_entity = 'targets' then
    if not integration._id_ok(r -> 'source_target_id') then e := array_append(e, 'BAD_SOURCE_TARGET_ID'); end if;
    if coalesce(r ->> 'target_month', '') !~ '^\d{4}-(0[1-9]|1[0-2])$' then e := array_append(e, 'BAD_TARGET_MONTH'); end if;
    if coalesce(r ->> 'metric', '') not in ('net_sales','gross_profit','orders') then e := array_append(e, 'BAD_METRIC'); end if;
    if not integration._money_ok(r -> 'target_amount') then e := array_append(e, 'BAD_TARGET_AMOUNT'); end if;
    if coalesce(r ->> 'currency_code', '') !~ '^[A-Z]{3}$' then e := array_append(e, 'BAD_CURRENCY'); end if;

  elsif p_entity = 'control_totals' then
    if not integration._date_ok(r -> 'control_date')    then e := array_append(e, 'BAD_CONTROL_DATE'); end if;
    if not integration._int_ok(r -> 'order_lines', 0)   then e := array_append(e, 'BAD_ORDER_LINES'); end if;
    if not integration._money_ok(r -> 'net_sales')      then e := array_append(e, 'BAD_NET_SALES'); end if;
  else
    e := array_append(e, 'UNKNOWN_ENTITY');
  end if;
  return e;
end $$;

-- The record's key, used for raw_record.source_id and quarantine.source_record_key.
create function integration._record_key(p_entity text, r jsonb) returns text language sql immutable set search_path = '' as $$
  select left(case p_entity
    when 'order_lines'         then r ->> 'source_order_line_id'
    when 'returns'             then r ->> 'source_return_line_id'
    when 'products'            then r ->> 'source_product_id'
    when 'inventory_snapshots' then (r ->> 'snapshot_date') || '|' || (r ->> 'source_product_id')
    when 'expenses'            then r ->> 'source_expense_id'
    when 'targets'             then r ->> 'source_target_id'
    when 'control_totals'      then r ->> 'control_date' end, 64) $$;

-- ---------------------------------------------------------------- apply one valid record
-- Returns 'loaded', 'unchanged' (an older version than the stored one) or 'deleted'. Raises SQLSTATE OS001 with a
-- reason code (ORDER_NOT_FOUND, FX_RATE_MISSING, DATE_OUT_OF_RANGE, KEY_CONFLICT) when the record cannot load.
create function integration._apply(p_entity text, p_org smallint, p_batch uuid, r jsonb) returns text
language plpgsql set search_path = '' as $$
declare
  v_upd   timestamptz := (r ->> 'source_updated_at')::timestamptz;
  v_del   boolean := coalesce((r ->> 'is_deleted')::boolean, false);
  v_old   record;
  v_date  date; v_dk int; v_fx numeric; v_pk bigint; v_ck smallint; v_cust bigint; v_city int; v_pay smallint; v_st smallint;
  v_cat   int; v_sub int; v_brand int; v_n int;
begin
  if p_entity = 'order_lines' then
    select sales_line_key, source_updated_at, date_key, source_order_id, line_no into v_old
      from core.fact_sales_line where org_key = p_org and source_order_line_id = r ->> 'source_order_line_id';
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    if v_del then
      if found then
        delete from core.fact_sales_line where sales_line_key = v_old.sales_line_key;
        perform integration._mark_changed(p_org, 'sales', v_old.date_key);
      end if;
      return 'deleted';
    end if;
    if exists (select 1 from core.fact_sales_line where org_key = p_org and source_order_id = r ->> 'source_order_id'
               and line_no = (r ->> 'line_no')::int and source_order_line_id <> r ->> 'source_order_line_id') then
      raise exception 'KEY_CONFLICT' using errcode = 'OS001';
    end if;
    v_date := integration._manila_date((r ->> 'order_ts')::timestamptz);
    v_dk   := integration._date_key(v_date);
    v_fx   := integration._fx(r ->> 'currency_code', v_date);
    v_pk   := integration._product_key(p_org, r ->> 'source_product_id',
                case when r ->> 'product_identity' = 'deleted_or_unknown' then 'Deleted or unknown product' end);
    v_ck   := integration._channel_key(r ->> 'channel_type', r ->> 'platform');
    v_cust := integration._customer_key(p_org, integration._text_or_null(r -> 'customer_ref'),
                case when r ->> 'order_status' = 'Completed' then v_date end);
    v_city := integration._city_key(integration._text_or_null(r -> 'region'), integration._text_or_null(r -> 'province'),
                                    integration._text_or_null(r -> 'city'));
    v_pay  := integration._payment_method_key(integration._text_or_null(r -> 'payment_method'));
    select status_key into v_st from core.dim_order_status where status_name = r ->> 'order_status';
    insert into core.fact_sales_line (org_key, source_order_id, source_order_line_id, line_no, order_ts, date_key,
      product_key, channel_key, customer_key, city_key, payment_method_key, status_key, source_status, quantity,
      unit_price, discount_amount, tax_amount, shipping_fee, unit_cost, cost_basis, discount_basis, product_identity,
      currency_code, fx_rate_to_php, source_updated_at, batch_id, loaded_at)
    values (p_org, r ->> 'source_order_id', r ->> 'source_order_line_id', (r ->> 'line_no')::int,
      (r ->> 'order_ts')::timestamptz, v_dk, v_pk, v_ck, v_cust, v_city, v_pay, v_st, r ->> 'source_status',
      (r ->> 'quantity')::int, (r ->> 'unit_price')::numeric, (r ->> 'discount_amount')::numeric,
      (r ->> 'tax_amount')::numeric, (r ->> 'shipping_fee')::numeric, (r ->> 'unit_cost')::numeric, r ->> 'cost_basis',
      r ->> 'discount_basis', coalesce(r ->> 'product_identity', 'known'), r ->> 'currency_code', v_fx, v_upd, p_batch, now())
    on conflict (org_key, source_order_line_id) do update set
      source_order_id = excluded.source_order_id, line_no = excluded.line_no, order_ts = excluded.order_ts,
      date_key = excluded.date_key, product_key = excluded.product_key, channel_key = excluded.channel_key,
      customer_key = excluded.customer_key, city_key = excluded.city_key, payment_method_key = excluded.payment_method_key,
      status_key = excluded.status_key, source_status = excluded.source_status, quantity = excluded.quantity,
      unit_price = excluded.unit_price, discount_amount = excluded.discount_amount, tax_amount = excluded.tax_amount,
      shipping_fee = excluded.shipping_fee, unit_cost = excluded.unit_cost, cost_basis = excluded.cost_basis,
      discount_basis = excluded.discount_basis, product_identity = excluded.product_identity,
      currency_code = excluded.currency_code, fx_rate_to_php = excluded.fx_rate_to_php,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    perform integration._mark_changed(p_org, 'sales', v_dk);
    if v_old.date_key is not null and v_old.date_key <> v_dk then perform integration._mark_changed(p_org, 'sales', v_old.date_key); end if;
    return 'loaded';

  elsif p_entity = 'returns' then
    select return_key, source_updated_at, date_key into v_old
      from core.fact_returns where org_key = p_org and source_return_line_id = r ->> 'source_return_line_id';
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    if v_del then
      if found then
        delete from core.fact_returns where return_key = v_old.return_key;
        perform integration._mark_changed(p_org, 'returns', v_old.date_key);
      end if;
      return 'deleted';
    end if;
    select channel_key into v_ck from core.fact_sales_line
     where org_key = p_org and source_order_line_id = r ->> 'source_order_line_id';
    if v_ck is null then raise exception 'ORDER_NOT_FOUND' using errcode = 'OS001'; end if;
    v_date := integration._manila_date((r ->> 'returned_at')::timestamptz);
    v_dk   := integration._date_key(v_date);
    v_fx   := integration._fx(r ->> 'currency_code', v_date);
    v_pk   := integration._product_key(p_org, r ->> 'source_product_id', null);
    insert into core.fact_returns (org_key, source_return_id, source_return_line_id, source_order_id, source_order_line_id,
      returned_at, date_key, product_key, channel_key, return_quantity, refund_amount, tax_refunded, reason, restocked,
      currency_code, fx_rate_to_php, source_updated_at, batch_id, loaded_at)
    values (p_org, r ->> 'source_return_id', r ->> 'source_return_line_id', r ->> 'source_order_id',
      r ->> 'source_order_line_id', (r ->> 'returned_at')::timestamptz, v_dk, v_pk, v_ck, (r ->> 'return_quantity')::int,
      (r ->> 'refund_amount')::numeric, (r ->> 'tax_refunded')::numeric, integration._text_or_null(r -> 'reason'),
      case when jsonb_typeof(r -> 'restocked') = 'boolean' then (r ->> 'restocked')::boolean end,
      r ->> 'currency_code', v_fx, v_upd, p_batch, now())
    on conflict (org_key, source_return_line_id) do update set
      source_return_id = excluded.source_return_id, source_order_id = excluded.source_order_id,
      source_order_line_id = excluded.source_order_line_id, returned_at = excluded.returned_at, date_key = excluded.date_key,
      product_key = excluded.product_key, channel_key = excluded.channel_key, return_quantity = excluded.return_quantity,
      refund_amount = excluded.refund_amount, tax_refunded = excluded.tax_refunded, reason = excluded.reason,
      restocked = excluded.restocked, currency_code = excluded.currency_code, fx_rate_to_php = excluded.fx_rate_to_php,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    perform integration._mark_changed(p_org, 'returns', v_dk);
    if v_old.date_key is not null and v_old.date_key <> v_dk then perform integration._mark_changed(p_org, 'returns', v_old.date_key); end if;
    return 'loaded';

  elsif p_entity = 'products' then
    select product_key, source_updated_at, is_placeholder into v_old
      from core.dim_product where org_key = p_org and source_product_id = r ->> 'source_product_id';
    if found and not v_old.is_placeholder and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    if v_del then
      if found then
        update core.dim_product set is_active = false, source_updated_at = v_upd where product_key = v_old.product_key;
      end if;
      return 'deleted';
    end if;
    -- category: organization label -> category_map -> warehouse category; else the organization's Unmapped category
    select m.category_key into v_cat from core.category_map m
     where m.org_key = p_org and m.source_category = integration._text_or_null(r -> 'category');
    if v_cat is null then
      select category_key into v_cat from core.dim_category where org_key = p_org and category_name = 'Unmapped';
    end if;
    insert into core.dim_subcategory (category_key, subcategory_name)
    values (v_cat, coalesce(left(integration._text_or_null(r -> 'subcategory'), 120),
                            case when exists (select 1 from core.dim_category where category_key = v_cat and category_name = 'Unmapped')
                                 then 'Unknown' else 'General' end))
    on conflict (category_key, subcategory_name) do update set subcategory_name = excluded.subcategory_name
    returning subcategory_key into v_sub;
    insert into core.dim_brand (brand_name) values (coalesce(left(integration._text_or_null(r -> 'brand'), 120), 'Unknown'))
    on conflict (brand_name) do update set brand_name = excluded.brand_name returning brand_key into v_brand;
    insert into core.dim_product (org_key, source_product_id, sku, product_name, subcategory_key, brand_key,
      source_category, source_subcategory, list_price, unit_cost, cost_basis, is_active, is_placeholder, source_updated_at)
    values (p_org, r ->> 'source_product_id', integration._text_or_null(r -> 'sku'), left(btrim(r ->> 'product_name'), 300),
      v_sub, v_brand, integration._text_or_null(r -> 'category'), integration._text_or_null(r -> 'subcategory'),
      (r ->> 'list_price')::numeric, (r ->> 'unit_cost')::numeric, r ->> 'cost_basis', (r ->> 'is_active')::boolean, false, v_upd)
    on conflict (org_key, source_product_id) do update set
      sku = excluded.sku, product_name = excluded.product_name, subcategory_key = excluded.subcategory_key,
      brand_key = excluded.brand_key, source_category = excluded.source_category,
      source_subcategory = excluded.source_subcategory, list_price = excluded.list_price, unit_cost = excluded.unit_cost,
      cost_basis = excluded.cost_basis, is_active = excluded.is_active, is_placeholder = false,
      source_updated_at = excluded.source_updated_at;
    return 'loaded';

  elsif p_entity = 'inventory_snapshots' then
    v_date := (r ->> 'snapshot_date')::date;
    v_dk   := integration._date_key(v_date);
    v_pk   := integration._product_key(p_org, r ->> 'source_product_id', null);
    select source_updated_at into v_old from core.fact_inventory_snapshot
     where org_key = p_org and date_key = v_dk and product_key = v_pk;
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    v_fx := integration._fx(r ->> 'currency_code', v_date);
    insert into core.fact_inventory_snapshot (org_key, date_key, product_key, quantity_on_hand, quantity_reserved,
      reorder_level, unit_cost, cost_basis, currency_code, fx_rate_to_php, source_updated_at, batch_id, loaded_at)
    values (p_org, v_dk, v_pk, (r ->> 'quantity_on_hand')::int, (r ->> 'quantity_reserved')::int,
      (r ->> 'reorder_level')::int, (r ->> 'unit_cost')::numeric, r ->> 'cost_basis', r ->> 'currency_code', v_fx, v_upd, p_batch, now())
    on conflict (org_key, date_key, product_key) do update set
      quantity_on_hand = excluded.quantity_on_hand, quantity_reserved = excluded.quantity_reserved,
      reorder_level = excluded.reorder_level, unit_cost = excluded.unit_cost, cost_basis = excluded.cost_basis,
      currency_code = excluded.currency_code, fx_rate_to_php = excluded.fx_rate_to_php,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    perform integration._mark_changed(p_org, 'inventory', v_dk);
    return 'loaded';

  elsif p_entity = 'expenses' then
    select expense_key, source_updated_at, date_key into v_old
      from core.fact_expenses where org_key = p_org and source_expense_id = r ->> 'source_expense_id';
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    v_date := (r ->> 'expense_date')::date;
    v_dk   := integration._date_key(v_date);
    v_fx   := integration._fx(r ->> 'currency_code', v_date);
    -- a category the warehouse does not know yet is created under the Unmapped group for the Super Admin to classify
    insert into core.dim_expense_category (expense_group_key, category_name)
    select expense_group_key, left(btrim(r ->> 'category'), 120) from core.dim_expense_group where group_name = 'Unmapped'
    on conflict (category_name) do nothing;
    insert into core.fact_expenses (org_key, source_expense_id, date_key, expense_category_key, source_category,
      description, amount, tax_amount, currency_code, fx_rate_to_php, source_updated_at, batch_id, loaded_at)
    values (p_org, r ->> 'source_expense_id', v_dk,
      (select expense_category_key from core.dim_expense_category where category_name = left(btrim(r ->> 'category'), 120)),
      btrim(r ->> 'category'), integration._text_or_null(r -> 'description'), (r ->> 'amount')::numeric,
      (r ->> 'tax_amount')::numeric, r ->> 'currency_code', v_fx, v_upd, p_batch, now())
    on conflict (org_key, source_expense_id) do update set
      date_key = excluded.date_key, expense_category_key = excluded.expense_category_key,
      source_category = excluded.source_category, description = excluded.description, amount = excluded.amount,
      tax_amount = excluded.tax_amount, currency_code = excluded.currency_code, fx_rate_to_php = excluded.fx_rate_to_php,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    perform integration._mark_changed(p_org, 'expenses', v_dk);
    if v_old.date_key is not null and v_old.date_key <> v_dk then perform integration._mark_changed(p_org, 'expenses', v_old.date_key); end if;
    return 'loaded';

  elsif p_entity = 'targets' then
    v_date := ((r ->> 'target_month') || '-01')::date;
    v_dk   := integration._date_key(v_date);
    select source_updated_at, source_target_id into v_old from core.fact_targets
     where org_key = p_org and target_month_key = v_dk and metric = r ->> 'metric';
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    if exists (select 1 from core.fact_targets where org_key = p_org and source_target_id = r ->> 'source_target_id'
               and (target_month_key, metric) is distinct from (v_dk, r ->> 'metric')) then
      raise exception 'KEY_CONFLICT' using errcode = 'OS001';
    end if;
    v_fx := integration._fx(r ->> 'currency_code', v_date);
    insert into core.fact_targets (org_key, target_month_key, metric, source_target_id, target_amount, currency_code,
      fx_rate_to_php, source_updated_at, batch_id, loaded_at)
    values (p_org, v_dk, r ->> 'metric', r ->> 'source_target_id', (r ->> 'target_amount')::numeric, r ->> 'currency_code',
      v_fx, v_upd, p_batch, now())
    on conflict (org_key, target_month_key, metric) do update set
      source_target_id = excluded.source_target_id, target_amount = excluded.target_amount,
      currency_code = excluded.currency_code, fx_rate_to_php = excluded.fx_rate_to_php,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    perform integration._mark_changed(p_org, 'targets', v_dk);
    return 'loaded';

  elsif p_entity = 'control_totals' then
    v_date := (r ->> 'control_date')::date;
    perform integration._date_key(v_date);
    select source_updated_at into v_old from core.source_control_total where org_key = p_org and control_date = v_date;
    if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    insert into core.source_control_total (org_key, control_date, order_lines, net_sales, source_updated_at, batch_id, loaded_at)
    values (p_org, v_date, (r ->> 'order_lines')::int, (r ->> 'net_sales')::numeric, v_upd, p_batch, now())
    on conflict (org_key, control_date) do update set
      order_lines = excluded.order_lines, net_sales = excluded.net_sales,
      source_updated_at = excluded.source_updated_at, batch_id = excluded.batch_id, loaded_at = excluded.loaded_at;
    return 'loaded';
  end if;
  raise exception 'UNKNOWN_ENTITY' using errcode = 'OS001';
end $$;

-- ---------------------------------------------------------------- reconciliation (22.6)
-- Completed sales lines loaded vs the organization's own control total, per Manila day, within the tolerance setting.
create function integration.reconcile(p_org smallint, p_dates date[]) returns int
language plpgsql security definer set search_path = '' as $$
declare v_tol numeric := coalesce((select (setting_value #>> '{}')::numeric from app.system_settings
                                    where setting_key = 'reconciliation_tolerance_php'), 1.00);
        n int;
begin
  insert into integration.reconciliation as rc (org_key, control_date, control_lines, control_net_sales, loaded_lines,
    loaded_net_sales, diff_net_sales, tolerance_php, status, checked_at)
  select p_org, d, c.order_lines, c.net_sales, coalesce(l.lines, 0), coalesce(l.net, 0),
         c.net_sales - coalesce(l.net, 0), v_tol,
         case when c.org_key is null then 'no_control_total'
              when abs(c.net_sales - coalesce(l.net, 0)) <= v_tol and c.order_lines = coalesce(l.lines, 0) then 'match'
              else 'mismatch' end,
         now()
  from unnest(p_dates) d
  left join core.source_control_total c on c.org_key = p_org and c.control_date = d
  left join lateral (
    select count(*)::int as lines, sum(f.net_sales_php) as net
    from core.fact_sales_line f join core.dim_order_status s using (status_key)
    where f.org_key = p_org and f.date_key = to_char(d, 'YYYYMMDD')::int and s.status_name = 'Completed') l on true
  where d is not null
  on conflict (org_key, control_date) do update set
    control_lines = excluded.control_lines, control_net_sales = excluded.control_net_sales,
    loaded_lines = excluded.loaded_lines, loaded_net_sales = excluded.loaded_net_sales,
    diff_net_sales = excluded.diff_net_sales, tolerance_php = excluded.tolerance_php, status = excluded.status,
    checked_at = excluded.checked_at;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------- the entry point
create function integration.load_page(p_batch_id uuid, p_page jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  b integration.sync_batch; v_org_code text; v_req_cost boolean; v_entity text;
  rec jsonb; v_reasons text[]; v_outcome text; v_key text; v_state text; v_msg text;
  n_recv int := 0; n_loaded int := 0; n_unchanged int := 0; n_deleted int := 0; n_rejected int := 0;
  v_dates date[] := '{}'; v_d date;
begin
  select * into b from integration.sync_batch where batch_id = p_batch_id for update;
  if not found then raise exception 'BATCH_NOT_FOUND' using errcode = 'PT404'; end if;
  if b.status <> 'running' then raise exception 'BATCH_NOT_RUNNING: %', b.status using errcode = 'PT409'; end if;
  v_entity := p_page ->> 'entity';
  if v_entity is distinct from b.entity then raise exception 'PAGE_ENTITY_MISMATCH' using errcode = 'PT400'; end if;
  if p_page ->> 'contract_version' is distinct from '1.3' then raise exception 'PAGE_CONTRACT_VERSION' using errcode = 'PT400'; end if;
  if jsonb_typeof(p_page -> 'data') is distinct from 'array'
     or (p_page ->> 'count')::int is distinct from jsonb_array_length(p_page -> 'data') then
    raise exception 'PAGE_COUNT_MISMATCH' using errcode = 'PT400';
  end if;
  select org_code into v_org_code from org.organization where org_key = b.org_key;
  v_req_cost := coalesce((select (setting_value #>> '{}')::boolean from app.system_settings
                           where setting_key = 'require_unit_cost'), false);

  for rec in select value from jsonb_array_elements(p_page -> 'data') loop
    n_recv := n_recv + 1;
    v_key := integration._record_key(v_entity, rec);
    v_reasons := integration._validate(v_entity, rec, v_org_code, v_req_cost);
    if cardinality(v_reasons) = 0 then
      begin
        v_outcome := integration._apply(v_entity, b.org_key, p_batch_id, rec);
      exception
        when sqlstate 'OS001' then v_reasons := array[sqlerrm];
        when others then
          get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text;
          v_reasons := array['LOAD_ERROR_' || v_state];
      end;
    end if;

    if cardinality(v_reasons) > 0 then
      n_rejected := n_rejected + 1;
      insert into integration.raw_record (batch_id, org_key, entity, source_id, source_updated_at, payload, status, reject_reasons)
      values (p_batch_id, b.org_key, v_entity, v_key,
              case when integration._ts_ok(rec -> 'source_updated_at') then (rec ->> 'source_updated_at')::timestamptz end,
              rec, 'rejected', to_jsonb(v_reasons));
      insert into integration.quarantine_record (batch_id, org_key, entity, source_record_key, payload, reasons)
      values (p_batch_id, b.org_key, v_entity, v_key, rec, to_jsonb(v_reasons))
      on conflict (batch_id, entity, source_record_key) where source_record_key is not null do nothing;
    else
      if v_outcome = 'loaded' then n_loaded := n_loaded + 1;
      elsif v_outcome = 'unchanged' then n_unchanged := n_unchanged + 1;
      else n_deleted := n_deleted + 1; end if;
      insert into integration.raw_record (batch_id, org_key, entity, source_id, source_updated_at, payload, status)
      values (p_batch_id, b.org_key, v_entity, v_key, (rec ->> 'source_updated_at')::timestamptz, rec, v_outcome);
      -- dates whose reconciliation must be re-checked
      if v_entity = 'order_lines' and v_outcome = 'loaded' then
        v_dates := v_dates || integration._manila_date((rec ->> 'order_ts')::timestamptz);
      elsif v_entity = 'control_totals' then
        v_dates := v_dates || (rec ->> 'control_date')::date;
      end if;
    end if;
  end loop;

  if v_entity = 'order_lines' then   -- a deleted line changes its old date: re-check every date marked by this batch
    v_dates := v_dates || array(select to_date(date_key::text, 'YYYYMMDD') from integration.changed_date
                                 where org_key = b.org_key and fact = 'sales' and marked_at >= b.started_at);
  end if;
  if cardinality(v_dates) > 0 then
    perform integration.reconcile(b.org_key, array(select distinct x from unnest(v_dates) x));
  end if;

  update integration.sync_batch set
    records_received = records_received + n_recv,
    records_accepted = records_accepted + n_loaded + n_unchanged + n_deleted,
    records_rejected = records_rejected + n_rejected
  where batch_id = p_batch_id;

  return jsonb_build_object('entity', v_entity, 'received', n_recv, 'loaded', n_loaded, 'unchanged', n_unchanged,
                            'deleted', n_deleted, 'rejected', n_rejected);
end $$;

-- Retention for staging (22.13: raw records kept 30 days). Quarantine keeps its own copy and is never purged here.
create function integration.purge_raw_records() returns int
language plpgsql security definer set search_path = '' as $$
declare n int; v_days int := coalesce((select (setting_value #>> '{}')::int from app.system_settings
                                        where setting_key = 'raw_retention_days'), 30);
begin
  delete from integration.raw_record where received_at < now() - make_interval(days => v_days);
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------- privileges
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'integration'::regnamespace
             and p.proname in ('_money_ok','_id_ok','_ts_ok','_date_ok','_int_ok','_text_or_null','_manila_date','_date_key',
                               '_fx','_product_key','_channel_key','_customer_key','_city_key','_payment_method_key',
                               '_mark_changed','_validate','_record_key','_apply','reconcile','load_page','purge_raw_records')
  loop execute format('revoke all on function %s from public, anon, authenticated', f.sig); end loop;
end $$;
grant execute on function integration.load_page(uuid, jsonb), integration.reconcile(smallint, date[]),
  integration.purge_raw_records() to omnispace_worker;
