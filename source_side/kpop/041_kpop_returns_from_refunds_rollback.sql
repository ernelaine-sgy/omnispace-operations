-- Undo patch 041 on KpopHAVEN PH's store: returns go back to "not sent", as before 22 Dec 2026.
-- Returns already copied stay in OmniSpace's central warehouse until removed there; turn KpopHAVEN's
-- "sends returns" setting off in OmniSpace first so they are not deducted.
begin;

create or replace view omnispace_api.v_returns as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;

create or replace view omnispace_api.v_withheld as
select 'order_lines'::text as entity,
       c.line_key as record_key,
       c.order_id,
       c.variant_id,
       case when m.order_status is null then 'UNMAPPED_STATUS:' || c.fulfillment
            else 'DISCOUNT_ALLOCATION_REFUSED' end as reason
  from omnispace_api.v_line_calc c
  left join omnispace_api.status_map m on m.source_status = c.fulfillment
 where c.eligible and (c.disc_refused or m.order_status is null);

drop view if exists omnispace_api.v_return_calc;

create or replace function omnispace_api.meta() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'organization_code',    (select value from omnispace_api.config where key = 'organization_code'),
    'contract_version',     '1.3',
    'timezone',             'Asia/Manila',
    'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
    'order_time_precision', 'datetime',
    'tax_basis',            'not_tracked',
    'supports', jsonb_build_object('returns', false, 'expenses', false, 'targets', false,
                                   'inventory_history', false, 'channel', true))
$$;

delete from omnispace_api.config where key = 'returns_published_at';

commit;
