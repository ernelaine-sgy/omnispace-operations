-- 050 (ProGear PH Sports Center): send each customer's name already masked, e.g. "E****** S****", with every order
-- line. Runs in ProGear's own Supabase project (SQL editor), by its owner. The real name never leaves ProGear's
-- database: OmniSpace receives only the masked form, and OmniSpace's loader and database refuse anything that is not
-- in that form. Requires OmniSpace database update 62 to show it.
--
-- What changes: one helper function, omnispace_api.mask_name(text), and one new key in omnispace_api.v_order_lines,
-- customer_name_masked. Everything else in the view is unchanged (same columns, same filters).
-- After installing: OmniSpace re-reads ProGear's order lines once (warehouse-sync, command "replay"), so lines sent
-- earlier pick up the masked name. Undo: 050_progear_masked_customer_names_rollback.sql.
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
    c.sale_item_id::text AS record_key,
    jsonb_build_object('source_order_id', c.order_number, 'source_order_line_id', c.sale_item_id::text, 'line_no', c.line_no, 'order_ts', omnispace_api.iso(c.order_date), 'order_status', m.order_status, 'source_status', c.status, 'channel_type',
        CASE
            WHEN c.sales_channel = ANY (ARRAY['Online'::text, 'Walk-in'::text]) THEN c.sales_channel
            ELSE NULL::text
        END, 'platform', NULL::unknown, 'region', NULL::unknown, 'province', NULL::unknown, 'city', NULL::unknown, 'payment_method',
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
  WHERE NOT c.disc_refused AND NOT c.tax_refused AND omnispace_api.ok_id(c.order_number) AND c.order_number !~~ 'PG-OPS-SALE-%'::text;
revoke all on omnispace_api.v_order_lines from public, anon, authenticated;

commit;
