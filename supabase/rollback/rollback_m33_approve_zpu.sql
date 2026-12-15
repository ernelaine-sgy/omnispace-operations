-- Rollback of migration 33: ZPU goes back to the pending placeholder ZPU_PENDING, the facts lose data_label, the
-- calendar starts on 2024-01-01 again, and integration._apply is restored exactly as migration 31 left it.
-- Refused once ZPU has been synchronized (any sync batch), because its records would then lose their organization.
begin;

do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'core' and table_name = 'fact_sales_line'
                 and column_name = 'data_label') then
    raise exception 'M33 is not installed here; nothing to roll back.';
  end if;
  if exists (select 1 from integration.sync_batch b join org.organization o using (org_key) where o.org_code = 'ZPU') then
    raise exception 'ZPU has already been synchronized; roll back by hand after removing its records.';
  end if;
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


alter table core.fact_sales_line         drop column data_label;
alter table core.fact_returns            drop column data_label;
alter table core.fact_inventory_snapshot drop column data_label;
alter table core.fact_expenses           drop column data_label;
alter table core.fact_targets            drop column data_label;
alter table core.source_control_total    drop column data_label;

delete from core.dim_date where date_key < 20240101;
alter table core.dim_date drop constraint dim_date_date_key_check;
alter table core.dim_date add constraint dim_date_date_key_check check (date_key between 20240101 and 20281231);

delete from org.org_connection where org_key = (select org_key from org.organization where org_code = 'ZPU');
delete from org.source_system where system_code = 'ZPU_COMPUTERS';
update org.organization
   set org_code = 'ZPU_PENDING', is_active = false, registry_status = 'pending',
       registry_note = 'Development record. Organization code, adapter and capabilities not yet approved; source SQL awaits inspection. No connection, capabilities or synchronization may be configured while pending.'
 where org_code = 'ZPU';

select audit.write_event('migration.rollback_m33_approve_zpu', 'org.organization', 'ZPU_PENDING', null, 'success',
  '{"rolled_back":["20261212000033"]}'::jsonb, 'system');
commit;
