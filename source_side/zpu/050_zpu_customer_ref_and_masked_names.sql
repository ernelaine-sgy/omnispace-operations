-- 050 (ZPU Computers PH): send a customer code and the customer's name already masked, e.g. "E****** S****", with
-- every order line. Runs in ZPU's own Supabase project (SQL editor), by its owner. Until now ZPU sent no customer code,
-- so all its sales sat under one "unknown customer" in OmniSpace and it had no top customers.
--
-- What changes: one helper function, omnispace_api.mask_name(text), and two keys in the first part of
-- omnispace_api.v_order_lines: customer_ref becomes 'ZPU-CUST-' plus the ordering account's id (orders.user_id, an
-- opaque code), and the new key customer_name_masked, masked from orders.customer. The real name, e-mail, phone and
-- address never leave ZPU's database. Deleted lines (the second part) are unchanged. Needs OmniSpace database update 62.
-- After installing: OmniSpace re-reads ZPU's order lines once (warehouse-sync, command "replay").
-- Undo: 050_zpu_customer_ref_and_masked_names_rollback.sql.
begin;

-- Each word: its first letter in capitals, then one star per remaining letter (at least one, at most nine).
-- Words that do not start with a letter are dropped; at most five words. "Ernelaine Sy" -> "E******** S*".
create or replace function omnispace_api.mask_name(p text) returns text
language sql immutable set search_path = '' as $$
  select nullif(string_agg(upper(left(w, 1)) || repeat('*', least(greatest(char_length(w) - 1, 1), 9)), ' ' order by o), '')
    from regexp_split_to_table(btrim(coalesce(p, '')), '\s+') with ordinality as t(w, o)
   where w ~ '^[[:alpha:]]' and o <= 5 $$;
revoke all on function omnispace_api.mask_name(text) from public, anon, authenticated;

create or replace view omnispace_api.v_order_lines as
 SELECT omnispace_api.ms(c.stamp) AS source_updated_at,
    c.line_id::text AS record_key,
    jsonb_build_object('source_order_id', c.order_no::text, 'source_order_line_id', c.line_id::text, 'line_no', c.line_no, 'order_ts', omnispace_api.iso(c.order_ts), 'order_status', COALESCE(m.order_status, 'Cancelled'::text), 'source_status', "left"(c.status, 64), 'channel_type', 'Online', 'platform', NULL::unknown, 'region', NULL::unknown, 'province', NULL::unknown, 'city', NULL::unknown, 'payment_method', omnispace_api.payment_method(c.pay), 'customer_ref',
        CASE
            WHEN o2.user_id IS NOT NULL THEN 'ZPU-CUST-'::text || o2.user_id::text
            ELSE NULL::text
        END, 'source_product_id',
        CASE
            WHEN c.product_known THEN c.product_id::text
            ELSE omnispace_api.placeholder_product(c.is_build)
        END, 'product_identity',
        CASE
            WHEN c.product_known THEN 'known'::text
            ELSE 'deleted_or_unknown'::text
        END, 'quantity', c.qty, 'unit_price', omnispace_api.money(c.unit_ex), 'discount_amount', '0.00', 'discount_basis', 'tracked', 'tax_amount', omnispace_api.money(c.tax), 'shipping_fee', '0.00', 'unit_cost', omnispace_api.money(omnispace_api.cost_ex(c.unit_cost)), 'cost_basis', c.cost_basis, 'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(c.stamp), 'is_deleted', c.excluded, 'data_label', omnispace_api.label_for(c.order_no))
      || jsonb_build_object('customer_name_masked', omnispace_api.mask_name(o2.customer)) AS record
   FROM omnispace_api.v_line_calc c
     LEFT JOIN omnispace_api.status_map m ON m.source_status = c.status
     LEFT JOIN public.orders o2 ON o2.no = c.order_no
  WHERE (m.order_status IS NOT NULL OR c.excluded) AND c.qty >= 1 AND c.qty <= 100000
UNION ALL
 SELECT omnispace_api.ms(t.stamp) AS source_updated_at,
    t.row_key AS record_key,
    jsonb_build_object('source_order_id', t.info ->> 'order_no'::text, 'source_order_line_id', t.row_key, 'line_no', GREATEST(COALESCE((t.info ->> 'line_no'::text)::integer, 1), 1), 'order_ts', omnispace_api.iso(t.deleted_at), 'order_status', 'Cancelled', 'source_status', 'deleted', 'channel_type', 'Online', 'payment_method', NULL::unknown, 'customer_ref', NULL::unknown, 'source_product_id', COALESCE(t.info ->> 'product_id'::text, omnispace_api.placeholder_product(COALESCE((t.info ->> 'name_is_build'::text)::boolean, false))), 'product_identity',
        CASE
            WHEN (t.info ->> 'product_id'::text) IS NULL THEN 'deleted_or_unknown'::text
            ELSE 'known'::text
        END, 'quantity', 1, 'unit_price', '0.00', 'discount_amount', '0.00', 'discount_basis', 'tracked', 'tax_amount', '0.00', 'shipping_fee', '0.00', 'unit_cost', NULL::unknown, 'cost_basis', 'not_tracked', 'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(t.stamp), 'is_deleted', true, 'data_label', omnispace_api.label_for((t.info ->> 'order_no'::text)::bigint)) AS record
   FROM ( SELECT DISTINCT ON (d.row_key) d.row_key,
            d.info,
            d.deleted_at,
            GREATEST(d.deleted_at, omnispace_api.label_stamp()) AS stamp
           FROM omnispace_api.deleted_row d
          WHERE d.table_name = 'order_items'::text
          ORDER BY d.row_key, d.deleted_at DESC) t
  WHERE NOT (EXISTS ( SELECT 1
           FROM order_items i
          WHERE i.id::text = t.row_key));

revoke all on omnispace_api.v_order_lines from public, anon, authenticated;

commit;
