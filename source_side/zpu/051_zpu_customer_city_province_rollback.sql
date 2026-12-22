-- Undo 051 (ZPU Computers PH): the order-lines view as patch 050 left it (no city or province); drop place_name.
begin;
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
drop function if exists omnispace_api.place_name(text);
commit;
