-- 051 (ProGear PH Sports Center): send each sale line's city and province, never the street. Runs in the store's own Supabase
-- project (SQL editor) after 050. Delivery orders whose shipping address has exactly three parts (street, city, province) send the city and province; the street never leaves. Today 1 of ProGear's 18 lines has such an address; the rest are pickups or marked as historical seed addresses, which send none.
-- OmniSpace then shows customers by city and province (groups of 5 or more) and, to Super Admins, each top customer's
-- city. After installing, OmniSpace re-reads the store's order lines once (warehouse-sync, command "replay").
-- Undo: 051_*_rollback.sql (puts back the 050 view and drops place_name).
begin;

-- A place name as OmniSpace keeps it: "Bacolod", "bacolod city" and "Bacolod City" all become "Bacolod City" (likewise
-- Talisay and Silay); any other plain name of letters is kept as written; anything else (digits, a street) gives null.
create or replace function omnispace_api.place_name(p text) returns text
language sql immutable set search_path = '' as $$
  select case
    when p ~* '^\s*(bacolod|talisay|silay)(\s+city)?\s*$' then initcap(lower(substring(btrim(p) from '^[A-Za-z]+'))) || ' City'
    when btrim(p) ~ '^[[:alpha:]][[:alpha:] .''-]{1,59}$' then btrim(p)
  end $$;
revoke all on function omnispace_api.place_name(text) from public, anon, authenticated;

create or replace view omnispace_api.v_order_lines as
 SELECT omnispace_api.ms(c.stamp) AS source_updated_at,
    c.sale_item_id::text AS record_key,
    jsonb_build_object('source_order_id', c.order_number, 'source_order_line_id', c.sale_item_id::text, 'line_no', c.line_no, 'order_ts', omnispace_api.iso(c.order_date), 'order_status', m.order_status, 'source_status', c.status, 'channel_type',
        CASE
            WHEN c.sales_channel = ANY (ARRAY['Online'::text, 'Walk-in'::text]) THEN c.sales_channel
            ELSE NULL::text
        END, 'platform', NULL::unknown, 'region', NULL::unknown, 'province', CASE WHEN s.fulfillment_method = 'Delivery' AND array_length(regexp_split_to_array(s.shipping_address, '\s*,\s*'), 1) = 3 AND omnispace_api.place_name((regexp_split_to_array(s.shipping_address, '\s*,\s*'))[2]) IS NOT NULL THEN omnispace_api.place_name((regexp_split_to_array(s.shipping_address, '\s*,\s*'))[3]) END, 'city', CASE WHEN s.fulfillment_method = 'Delivery' AND array_length(regexp_split_to_array(s.shipping_address, '\s*,\s*'), 1) = 3 THEN omnispace_api.place_name((regexp_split_to_array(s.shipping_address, '\s*,\s*'))[2]) END, 'payment_method',
        CASE
            WHEN length(c.payment_method) <= 64 THEN c.payment_method
            ELSE NULL::text
        END, 'customer_ref',
        CASE
            WHEN c.customer_id IS NOT NULL THEN 'PSG-CUST-'::text || c.customer_id
            ELSE NULL::text
        END, 'source_product_id', c.variant_id::text, 'product_identity',
        CASE
            WHEN c.variant_known THEN 'known'::text
            ELSE 'deleted_or_unknown'::text
        END, 'quantity', c.quantity, 'unit_price', omnispace_api.money_c(c.unit_c), 'discount_amount', omnispace_api.money_c(c.discount_c), 'discount_basis', 'tracked', 'tax_amount', omnispace_api.money_c(c.tax_line_c), 'shipping_fee', omnispace_api.money_c(c.shipping_c), 'unit_cost',
        CASE
            WHEN c.unit_cost IS NOT NULL THEN omnispace_api.money_c(c.unit_cost * 100::numeric)
            ELSE NULL::text
        END, 'cost_basis',
        CASE
            WHEN c.unit_cost IS NOT NULL THEN 'at_sale'::text
            ELSE 'not_tracked'::text
        END, 'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(c.stamp), 'is_deleted', false)
      || jsonb_build_object('customer_name_masked', omnispace_api.mask_name(cu.full_name)) AS record
   FROM omnispace_api.v_line_calc c
     JOIN omnispace_api.status_map m ON m.source_status = c.status
     LEFT JOIN public.customers cu ON cu.id = c.customer_id
     LEFT JOIN public.sales s ON s.order_number = c.order_number
  WHERE NOT c.disc_refused AND NOT c.tax_refused AND omnispace_api.ok_id(c.order_number) AND c.order_number !~~ 'PG-OPS-SALE-%'::text;
revoke all on omnispace_api.v_order_lines from public, anon, authenticated;

commit;
