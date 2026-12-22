-- 051 (ZPU Computers PH): send each sale line's city and province, never the street. Runs in the store's own Supabase
-- project (SQL editor) after 050. ZPU keeps one free-text address per order and no province. The city is read from it only when it names Bacolod, Talisay or Silay, ZPU's three cities, and the province is then Negros Occidental, where all three are. Nothing else from the address leaves.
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
    c.line_id::text AS record_key,
    jsonb_build_object('source_order_id', c.order_no::text, 'source_order_line_id', c.line_id::text, 'line_no', c.line_no, 'order_ts', omnispace_api.iso(c.order_ts), 'order_status', COALESCE(m.order_status, 'Cancelled'::text), 'source_status', "left"(c.status, 64), 'channel_type', 'Online', 'platform', NULL::unknown, 'region', NULL::unknown, 'province', CASE WHEN omnispace_api.place_name("substring"(o2.address, '(?i)^.*\m(bacolod|talisay|silay)\M')) IS NOT NULL THEN 'Negros Occidental'::text END, 'city', omnispace_api.place_name("substring"(o2.address, '(?i)^.*\m(bacolod|talisay|silay)\M')), 'payment_method', omnispace_api.payment_method(c.pay), 'customer_ref',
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
