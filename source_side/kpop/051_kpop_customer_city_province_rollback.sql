-- Undo 051 (KpopHAVEN): the order-lines view as patch 050 left it (no city or province); drop place_name.
begin;
create or replace view omnispace_api.v_order_lines as
 SELECT omnispace_api.ms(v.stamp) AS source_updated_at,
    c.line_key AS record_key,
    jsonb_build_object('source_order_id', c.order_id::text, 'source_order_line_id', c.line_key, 'line_no', c.line_no, 'order_ts', omnispace_api.iso(c.placed_at), 'order_status', m.order_status, 'source_status', c.fulfillment, 'channel_type',
        CASE
            WHEN c.walk_in THEN 'Walk-in'::text
            ELSE 'Online'::text
        END, 'platform', NULL::unknown, 'region', NULL::unknown, 'province', NULL::unknown, 'city', NULL::unknown, 'payment_method', omnispace_api.payment_label(p.method::text), 'customer_ref',
        CASE
            WHEN cu.id IS NOT NULL THEN 'KPH-CUST-'::text || cu.id::text
            ELSE NULL::text
        END, 'source_product_id', c.variant_id::text, 'product_identity', 'known', 'quantity', c.quantity, 'unit_price', omnispace_api.money_c(v.unit_ex_c), 'discount_amount', omnispace_api.money_c(v.disc_ex_c), 'discount_basis', 'tracked', 'tax_amount', omnispace_api.money_c(v.tax_c), 'shipping_fee', omnispace_api.money_c(c.shipping_c), 'unit_cost', NULL::unknown, 'cost_basis', 'not_tracked', 'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(v.stamp), 'is_deleted', false, 'report_origin', c.report_origin)
      || jsonb_build_object('customer_name_masked', omnispace_api.mask_name(cu.display_name)) AS record
   FROM omnispace_api.v_line_calc c
     JOIN omnispace_api.v_line_vat v ON v.order_id = c.order_id AND v.variant_id = c.variant_id
     JOIN omnispace_api.status_map m ON m.source_status = c.fulfillment
     LEFT JOIN payments p ON p.order_id = c.order_id
     LEFT JOIN public.orders o2 ON o2.id = c.order_id
     LEFT JOIN public.customers cu ON cu.id = o2.customer_id
  WHERE c.eligible AND NOT c.disc_refused
UNION ALL
 SELECT omnispace_api.ms(t.deleted_at) AS source_updated_at,
    t.line_key AS record_key,
    jsonb_build_object('source_order_id', t.order_id::text, 'source_order_line_id', t.line_key, 'line_no', 1, 'order_ts', omnispace_api.iso(t.deleted_at), 'order_status', 'Cancelled', 'source_status', 'deleted', 'channel_type', NULL::unknown, 'payment_method', NULL::unknown, 'customer_ref', NULL::unknown, 'source_product_id', t.variant_id::text, 'product_identity', 'known', 'quantity', 1, 'unit_price', '0.00', 'discount_amount', '0.00', 'discount_basis', 'tracked', 'tax_amount', '0.00', 'shipping_fee', '0.00', 'unit_cost', NULL::unknown, 'cost_basis', 'not_tracked', 'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(t.deleted_at), 'is_deleted', true) AS record
   FROM ( SELECT split_part(d.row_key, ':'::text, 1)::uuid AS order_id,
            split_part(d.row_key, ':'::text, 2)::uuid AS variant_id,
            omnispace_api.line_key(split_part(d.row_key, ':'::text, 1)::uuid, split_part(d.row_key, ':'::text, 2)::uuid) AS line_key,
            max(d.deleted_at) AS deleted_at
           FROM omnispace_api.deleted_row d
          WHERE d.table_name = 'order_items'::text
          GROUP BY d.row_key) t
  WHERE NOT (EXISTS ( SELECT 1
           FROM order_items i
          WHERE i.order_id = t.order_id AND i.variant_id = t.variant_id));

revoke all on omnispace_api.v_order_lines from public, anon, authenticated;
drop function if exists omnispace_api.place_name(text);
commit;
