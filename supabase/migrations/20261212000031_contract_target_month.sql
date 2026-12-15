-- Migration 31: accept the contract's own target_month format (System Documentation contract v1.3).
-- Contract v1.3 (baseline/approved_baseline/contract_v1.3/omnispace-contract-v1.3.schema.json, $defs.target) sends
-- target_month as the first day of the month, "YYYY-MM-01". Migration 24 accepted only "YYYY-MM", so every real
-- target record would be quarantined as BAD_TARGET_MONTH and the target-versus-actual views would stay empty.
-- This replaces integration._validate and integration._apply with the same bodies as migration 24 except for two
-- lines: _validate accepts "YYYY-MM" or "YYYY-MM-01", and _apply takes the month from the first seven characters.
-- Nothing else changes; grants and ownership stay as they are (CREATE OR REPLACE keeps them).
-- Rollback: supabase/rollback/rollback_m31_contract_target_month.sql restores migration 24's two functions.

create or replace function integration._validate(p_entity text, r jsonb, p_org_code text, p_require_cost boolean) returns text[]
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
    if coalesce(r ->> 'target_month', '') !~ '^\d{4}-(0[1-9]|1[0-2])(-01)?$' then e := array_append(e, 'BAD_TARGET_MONTH'); end if;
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

create or replace function integration._apply(p_entity text, p_org smallint, p_batch uuid, r jsonb) returns text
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
    v_date := (left(r ->> 'target_month', 7) || '-01')::date;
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

select audit.write_event('migration.contract_target_month', 'integration', null, null, 'success',
  '{"milestone":4,"fix":"target_month accepts the contract format YYYY-MM-01"}'::jsonb, 'system');
