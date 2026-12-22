-- KpopHAVEN PH store, patch 042: send sales, returns and control totals without the 12% VAT, with the VAT separately.
--
-- Run in KpopHAVEN's own Supabase project, by its owner (one transaction). Nothing here changes a store table; it
-- replaces OmniSpace views and meta() in OmniSpace's own schema and adds one config row. Apply after patch 041.
--
-- Why (22 Dec 2026): every store charges 12% VAT, and the owner chose to show sales without it. ZPU and
-- ProSportsGear already send prices without VAT and the VAT as tax_amount. KpopHAVEN's prices include VAT and its
-- link sent them as they are with tax_amount 0, so its net sales were about 12% higher than the same sales elsewhere.
-- Now, per line (all in centavos):
--   unit price without VAT  = round(unit price x 100 / 112)
--   discount without VAT    = round(discount share x 100 / 112)
--   VAT                     = (gross - discount) - (quantity x unit price without VAT - discount without VAT)
-- so price without VAT plus VAT adds back exactly to what the customer paid for the line. Returns refund the line's
-- value without VAT and send its VAT as tax_refunded. The shipping fee is left as it is (OmniSpace keeps shipping
-- out of sales). meta() now says tax_basis 'inclusive' with tax_rate '0.12', the same as ZPU (prices include VAT; the link takes
-- it out). The contract requires tax_rate whenever tax_basis is inclusive; without it the loader rejects meta.
--
-- Every sale line, return and control total is stamped at least at the moment this patch ran (config
-- 'vat_published_at'), so the next OmniSpace warehouse sync reads all of them again and replaces the old figures.
-- Undo: 042_kpop_sales_without_vat_rollback.sql (it also re-stamps, so OmniSpace takes the VAT-inclusive figures back).

begin;

insert into omnispace_api.config (key, value)
values ('vat_published_at', omnispace_api.iso(now()))
on conflict (key) do update set value = excluded.value;

create or replace view omnispace_api.v_line_vat as
select c.order_id, c.variant_id, c.line_key, c.quantity, c.unit_price_centavos, c.gross_c, c.discount_c, c.disc_refused,
       round(c.unit_price_centavos * 100 / 112.0)                                     as unit_ex_c,
       case when c.discount_c is null then null else round(c.discount_c * 100 / 112.0) end as disc_ex_c,
       (c.gross_c - coalesce(c.discount_c, 0))
         - (c.quantity * round(c.unit_price_centavos * 100 / 112.0)
            - coalesce(round(c.discount_c * 100 / 112.0), 0))                          as tax_c,
       greatest(c.stamp, (select value::timestamptz from omnispace_api.config where key = 'vat_published_at')) as stamp
  from omnispace_api.v_line_calc c;

create or replace view omnispace_api.v_order_lines as
 SELECT omnispace_api.ms(v.stamp) AS source_updated_at,
    c.line_key AS record_key,
    jsonb_build_object('source_order_id', (c.order_id)::text, 'source_order_line_id', c.line_key, 'line_no', c.line_no,
      'order_ts', omnispace_api.iso(c.placed_at), 'order_status', m.order_status, 'source_status', c.fulfillment,
      'channel_type', CASE WHEN c.walk_in THEN 'Walk-in'::text ELSE 'Online'::text END,
      'platform', NULL::unknown, 'region', NULL::unknown, 'province', NULL::unknown, 'city', NULL::unknown,
      'payment_method', omnispace_api.payment_label((p.method)::text), 'customer_ref', NULL::unknown,
      'source_product_id', (c.variant_id)::text, 'product_identity', 'known', 'quantity', c.quantity,
      'unit_price', omnispace_api.money_c(v.unit_ex_c), 'discount_amount', omnispace_api.money_c(v.disc_ex_c),
      'discount_basis', 'tracked', 'tax_amount', omnispace_api.money_c(v.tax_c),
      'shipping_fee', omnispace_api.money_c(c.shipping_c), 'unit_cost', NULL::unknown, 'cost_basis', 'not_tracked',
      'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(v.stamp), 'is_deleted', false,
      'report_origin', c.report_origin) AS record
   FROM omnispace_api.v_line_calc c
     JOIN omnispace_api.v_line_vat v ON v.order_id = c.order_id AND v.variant_id = c.variant_id
     JOIN omnispace_api.status_map m ON m.source_status = c.fulfillment
     LEFT JOIN payments p ON p.order_id = c.order_id
  WHERE c.eligible AND NOT c.disc_refused
UNION ALL
 SELECT omnispace_api.ms(t.deleted_at) AS source_updated_at,
    t.line_key AS record_key,
    jsonb_build_object('source_order_id', (t.order_id)::text, 'source_order_line_id', t.line_key, 'line_no', 1,
      'order_ts', omnispace_api.iso(t.deleted_at), 'order_status', 'Cancelled', 'source_status', 'deleted',
      'channel_type', NULL::unknown, 'payment_method', NULL::unknown, 'customer_ref', NULL::unknown,
      'source_product_id', (t.variant_id)::text, 'product_identity', 'known', 'quantity', 1, 'unit_price', '0.00',
      'discount_amount', '0.00', 'discount_basis', 'tracked', 'tax_amount', '0.00', 'shipping_fee', '0.00',
      'unit_cost', NULL::unknown, 'cost_basis', 'not_tracked', 'currency_code', 'PHP',
      'source_updated_at', omnispace_api.iso(t.deleted_at), 'is_deleted', true) AS record
   FROM ( SELECT (split_part(d.row_key, ':'::text, 1))::uuid AS order_id,
            (split_part(d.row_key, ':'::text, 2))::uuid AS variant_id,
            omnispace_api.line_key((split_part(d.row_key, ':'::text, 1))::uuid, (split_part(d.row_key, ':'::text, 2))::uuid) AS line_key,
            max(d.deleted_at) AS deleted_at
           FROM omnispace_api.deleted_row d
          WHERE d.table_name = 'order_items'::text
          GROUP BY d.row_key) t
  WHERE NOT (EXISTS ( SELECT 1 FROM order_items i WHERE i.order_id = t.order_id AND i.variant_id = t.variant_id));

create or replace view omnispace_api.v_control_totals as
 WITH o AS (
   SELECT omnispace_api.manila_date(c.placed_at) AS d, c.order_id,
          bool_and(c.eligible) AS eligible, min(m.order_status) AS order_status, count(*) AS n,
          CASE WHEN bool_or(c.disc_refused) THEN 0::numeric
               ELSE GREATEST(sum(c.quantity * v.unit_ex_c - coalesce(v.disc_ex_c, 0)), 0::numeric) END AS net_ex,
          max(v.stamp) AS stamp
     FROM omnispace_api.v_line_calc c
     JOIN omnispace_api.v_line_vat v ON v.order_id = c.order_id AND v.variant_id = c.variant_id
     LEFT JOIN omnispace_api.status_map m ON m.source_status = c.fulfillment
    GROUP BY (omnispace_api.manila_date(c.placed_at)), c.order_id
 ), dl AS (
   SELECT max(deleted_row.deleted_at) AS t FROM omnispace_api.deleted_row
    WHERE deleted_row.table_name = ANY (ARRAY['orders'::text, 'order_items'::text])
 ), t AS (
   SELECT o.d,
          COALESCE(sum(o.n) FILTER (WHERE o.eligible AND o.order_status = 'Completed'::text), 0::numeric) AS lines,
          COALESCE(sum(o.net_ex) FILTER (WHERE o.eligible AND o.order_status = 'Completed'::text), 0::numeric) AS net_c,
          GREATEST(max(o.stamp), (SELECT dl.t FROM dl)) AS stamp
     FROM o GROUP BY o.d
 )
 SELECT omnispace_api.ms(stamp) AS source_updated_at, (d)::text AS record_key,
        jsonb_build_object('control_date', (d)::text, 'order_lines', lines, 'net_sales', omnispace_api.money_c(net_c),
                           'currency_code', 'PHP', 'source_updated_at', omnispace_api.iso(stamp)) AS record
   FROM t;

-- v_return_calc gains the VAT split, so it and the two views on it are rebuilt.
drop view omnispace_api.v_withheld;
drop view omnispace_api.v_returns;
drop view omnispace_api.v_return_calc;

create view omnispace_api.v_return_calc as
with rf as (
  select r.id                                  as refund_id,
         r.amount_centavos::numeric            as refund_c,
         r.state::text                         as state,
         r.reason,
         coalesce(r.completed_at, r.created_at) as returned_at,
         r.omnispace_updated_at                as refund_stamp,
         p.order_id,
         o.total_centavos::numeric             as order_total_c
    from public.refunds r
    join public.payment_events pe on pe.id = r.payment_event_id
    join public.payments p on p.id = pe.payment_id
    join public.orders o on o.id = p.order_id
), l as (
  select rf.*,
         c.variant_id, c.line_key, c.line_no, c.quantity, c.walk_in, c.eligible, c.disc_refused, c.stamp as line_stamp,
         m.order_status,
         greatest(c.quantity * v.unit_ex_c - coalesce(v.disc_ex_c, 0), 0) as line_net_c,
         v.tax_c                                                          as line_tax_c,
         v.stamp                                                          as vat_stamp
    from rf
    join omnispace_api.v_line_calc c on c.order_id = rf.order_id
    join omnispace_api.v_line_vat v on v.order_id = c.order_id and v.variant_id = c.variant_id
    left join omnispace_api.status_map m on m.source_status = c.fulfillment
)
select l.*,
       l.refund_id::text || '-' || l.line_no         as record_key,
       case
         when not l.eligible or l.disc_refused       then 'ORDER_NOT_SENT'
         when l.order_status is distinct from 'Completed' then 'ORDER_NOT_COMPLETED'
         when l.refund_c < l.order_total_c          then 'PARTIAL_REFUND_NO_ITEMS'
       end                                           as refusal,
       greatest(l.refund_stamp, l.line_stamp, l.vat_stamp,
                (select value::timestamptz from omnispace_api.config where key = 'returns_published_at')) as stamp
  from l;

create view omnispace_api.v_returns as
select omnispace_api.ms(x.stamp) as source_updated_at,
       x.record_key,
       jsonb_build_object(
         'source_return_id',      x.refund_id::text,
         'source_return_line_id', x.record_key,
         'source_order_id',       x.order_id::text,
         'source_order_line_id',  x.line_key,
         'source_product_id',     x.variant_id::text,
         'return_quantity',       x.quantity,
         'refund_amount',         omnispace_api.money_c(x.line_net_c),
         'tax_refunded',          omnispace_api.money_c(x.line_tax_c),
         'reason',                nullif(left(btrim(x.reason), 200), ''),
         'restocked',             null,
         'returned_at',           omnispace_api.iso(x.returned_at),
         'currency_code',         'PHP',
         'channel_type',          case when x.walk_in then 'Walk-in' else 'Online' end,
         'source_updated_at',     omnispace_api.iso(x.stamp),
         'is_deleted',            x.state <> 'completed') as record
  from omnispace_api.v_return_calc x
 where x.refusal is null or x.state <> 'completed';

create view omnispace_api.v_withheld as
select 'order_lines'::text as entity,
       c.line_key as record_key,
       c.order_id,
       c.variant_id,
       case when m.order_status is null then 'UNMAPPED_STATUS:' || c.fulfillment
            else 'DISCOUNT_ALLOCATION_REFUSED' end as reason
  from omnispace_api.v_line_calc c
  left join omnispace_api.status_map m on m.source_status = c.fulfillment
 where c.eligible and (c.disc_refused or m.order_status is null)
union all
select 'returns', x.record_key, x.order_id, x.variant_id, x.refusal
  from omnispace_api.v_return_calc x
 where x.refusal is not null and x.state = 'completed';

create or replace function omnispace_api.meta() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'organization_code',    (select value from omnispace_api.config where key = 'organization_code'),
    'contract_version',     '1.3',
    'timezone',             'Asia/Manila',
    'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
    'order_time_precision', 'datetime',
    'tax_basis',            'inclusive',
    'tax_rate',             '0.12',
    'supports', jsonb_build_object('returns', true, 'expenses', false, 'targets', false,
                                   'inventory_history', false, 'channel', true))
$$;

commit;
