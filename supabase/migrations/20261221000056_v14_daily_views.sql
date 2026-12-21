-- Migration 56: daily Contract v1.4 views, so the Suppliers and Inventory tabs follow the reporting period
-- (user request, 21 Dec 2026: every chart for any day, month or year). The views of migration 54 add everything up
-- for all time; these keep one row per organization, day (Asia/Manila) and supplier or movement type, and the
-- screen adds up the days of the period it shows. Read-only, security_invoker like the views of migration 54, so
-- the row-level security of the core tables still decides what a signed-in person sees.

create or replace view api.v_v14_receipts_daily with (security_invoker = true) as
  select o.org_code,
         r.supplier_id,
         r.supplier_name,
         coalesce(r.actual_receipt_date, (r.received_at at time zone 'Asia/Manila')::date) as receipt_date,
         count(*)::int as receipt_lines,
         sum(r.received_qty)::int as received_qty,
         sum(coalesce(r.damaged_or_returned_qty, 0))::int as damaged_qty,
         sum(case when r.promised_receipt_date is not null and r.actual_receipt_date is not null
                  then r.actual_receipt_date - r.promised_receipt_date end)::int as delay_days_sum,
         count(*) filter (where r.promised_receipt_date is not null and r.actual_receipt_date is not null)::int as delay_count
    from core.fact_purchase_receipts r
    join org.organization o on o.org_key = r.org_key
   group by o.org_code, r.supplier_id, r.supplier_name,
            coalesce(r.actual_receipt_date, (r.received_at at time zone 'Asia/Manila')::date);

create or replace view api.v_v14_movements_daily with (security_invoker = true) as
  select o.org_code,
         m.movement_type,
         (m.movement_timestamp at time zone 'Asia/Manila')::date as movement_date,
         count(*)::int as movement_count,
         sum(m.quantity_delta)::int as net_quantity_delta,
         sum(greatest(m.quantity_delta, 0))::int as units_in,
         sum(least(m.quantity_delta, 0))::int as units_out
    from core.fact_inventory_movements m
    join org.organization o on o.org_key = m.org_key
   group by o.org_code, m.movement_type, (m.movement_timestamp at time zone 'Asia/Manila')::date;

grant select on api.v_v14_receipts_daily, api.v_v14_movements_daily to authenticated;
