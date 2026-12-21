-- KpopHAVEN PH store, patch 041: send the store's refunds to OmniSpace as returns.
--
-- Run in KpopHAVEN's own Supabase project, by its owner (one transaction). Nothing here changes a store table; it
-- replaces two OmniSpace views (v_returns, v_withheld) and the meta() flag in OmniSpace's own schema, and adds one
-- config row.
--
-- Why (22 Dec 2026): v_returns was a placeholder ("where false"), so OmniSpace showed KpopHAVEN's returns as not sent,
-- while the store holds 75 completed refunds. Each one is the whole amount of a completed order, recorded as a
-- customer return (refunds -> payment_events -> payments -> orders). The store keeps no returned items, so:
--   * a refund that pays back the whole order total is sent as a return of every line of that order, at the line's
--     merchandise value (quantity x price, less its share of the order discount). The shipping fee the refund also
--     paid back is not part of a return; OmniSpace counts shipping as other operating revenue, not sales.
--   * a partial refund cannot say which items came back, so it is not sent: it shows in v_withheld as
--     PARTIAL_REFUND_NO_ITEMS. So does a refund on an order that is not completed (ORDER_NOT_COMPLETED).
--   * restocked is left empty: the store records no stock coming back with a refund.
-- A refund whose state is no longer completed is sent as a deletion, so OmniSpace takes it off again. A refund row
-- that is deleted outright cannot be sent that way (the contract needs the order and product on a deletion too); it
-- stays in OmniSpace until removed there. The store records refunds once and never deletes them today.
--
-- source_updated_at is at least the moment this patch ran (config 'returns_published_at'), because OmniSpace has been
-- reading this entity all along and its read point is already past the refunds' own dates.
-- After it runs, the next OmniSpace warehouse sync copies the returns; then KpopHAVEN's "sends returns" setting in
-- OmniSpace can be turned on so net sales are shown after returns.
-- Undo: 041_kpop_returns_from_refunds_rollback.sql.

begin;

insert into omnispace_api.config (key, value)
values ('returns_published_at', omnispace_api.iso(now()))
on conflict (key) do update set value = excluded.value;

create or replace view omnispace_api.v_return_calc as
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
         greatest(c.gross_c - coalesce(c.discount_c, 0), 0) as line_net_c
    from rf
    join omnispace_api.v_line_calc c on c.order_id = rf.order_id
    left join omnispace_api.status_map m on m.source_status = c.fulfillment
)
select l.*,
       l.refund_id::text || '-' || l.line_no         as record_key,
       case
         when not l.eligible or l.disc_refused       then 'ORDER_NOT_SENT'
         when l.order_status is distinct from 'Completed' then 'ORDER_NOT_COMPLETED'
         when l.refund_c < l.order_total_c          then 'PARTIAL_REFUND_NO_ITEMS'
       end                                           as refusal,
       greatest(l.refund_stamp, l.line_stamp,
                (select value::timestamptz from omnispace_api.config where key = 'returns_published_at')) as stamp
  from l;

create or replace view omnispace_api.v_returns as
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
         'tax_refunded',          '0.00',
         'reason',                nullif(left(btrim(x.reason), 200), ''),
         'restocked',             null,
         'returned_at',           omnispace_api.iso(x.returned_at),
         'currency_code',         'PHP',
         'channel_type',          case when x.walk_in then 'Walk-in' else 'Online' end,
         'source_updated_at',     omnispace_api.iso(x.stamp),
         'is_deleted',            x.state <> 'completed') as record
  from omnispace_api.v_return_calc x
 where x.refusal is null or x.state <> 'completed';

create or replace view omnispace_api.v_withheld as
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
    'tax_basis',            'not_tracked',
    'supports', jsonb_build_object('returns', true, 'expenses', false, 'targets', false,
                                   'inventory_history', false, 'channel', true))
$$;

commit;
