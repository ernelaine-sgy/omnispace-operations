-- Milestone 4 / migration 25: who can read the warehouse.
-- Default deny (RLS on every table). Writes happen only through integration.load_page / reconcile / purge, which run
-- as the owner and are executable by omnispace_worker alone. Reads, per the permission matrix (System Documentation
-- 2.1 and 20.6):
--   * every ACTIVE user (Executive and Super Admin): dimensions, facts, control totals, reconciliation, FX, mappings
--   * Super Admin only: raw records (staging) and the changed-date queue
-- The browser still never reads core directly: api views (reporting milestone) are security_invoker over these grants.

alter table core.dim_date               enable row level security;
alter table core.dim_order_status       enable row level security;
alter table core.dim_channel            enable row level security;
alter table core.dim_customer           enable row level security;
alter table core.dim_department         enable row level security;
alter table core.dim_category           enable row level security;
alter table core.dim_subcategory        enable row level security;
alter table core.dim_brand              enable row level security;
alter table core.dim_product            enable row level security;
alter table core.category_map           enable row level security;
alter table core.dim_region             enable row level security;
alter table core.dim_province           enable row level security;
alter table core.dim_city               enable row level security;
alter table core.dim_payment_type       enable row level security;
alter table core.dim_payment_method     enable row level security;
alter table core.dim_expense_group      enable row level security;
alter table core.dim_expense_category   enable row level security;
alter table core.fx_rate                enable row level security;
alter table core.fact_sales_line        enable row level security;
alter table core.fact_returns           enable row level security;
alter table core.fact_inventory_snapshot enable row level security;
alter table core.fact_expenses          enable row level security;
alter table core.fact_targets           enable row level security;
alter table core.fact_adjustment        enable row level security;
alter table core.source_control_total   enable row level security;
alter table integration.reconciliation  enable row level security;
alter table integration.changed_date    enable row level security;
alter table integration.raw_record      enable row level security;

grant usage on schema core to authenticated, omnispace_worker;

do $$ declare t text; begin
  foreach t in array array[
    'core.dim_date','core.dim_order_status','core.dim_channel','core.dim_customer','core.dim_department','core.dim_category',
    'core.dim_subcategory','core.dim_brand','core.dim_product','core.category_map','core.dim_region','core.dim_province',
    'core.dim_city','core.dim_payment_type','core.dim_payment_method','core.dim_expense_group','core.dim_expense_category',
    'core.fx_rate','core.fact_sales_line','core.fact_returns','core.fact_inventory_snapshot','core.fact_expenses',
    'core.fact_targets','core.fact_adjustment','core.source_control_total','integration.reconciliation']
  loop
    execute format('grant select on %s to authenticated', t);
    execute format('create policy active_read on %s for select to authenticated using ((select app.is_active()))', t);
  end loop;
end $$;
grant select on core.dim_organization to authenticated;

grant select on integration.raw_record, integration.changed_date to authenticated;
create policy raw_record_select   on integration.raw_record   for select to authenticated using ((select app.has_role('super_admin')));
create policy changed_date_select on integration.changed_date for select to authenticated using ((select app.has_role('super_admin')));

-- Data Integration screen: reconciliation per organization and day.
create view api.v_reconciliation with (security_invoker = true) as
  select r.org_key, o.org_code, r.control_date, r.control_lines, r.control_net_sales, r.loaded_lines, r.loaded_net_sales,
         r.diff_net_sales, r.tolerance_php, r.status, r.checked_at
  from integration.reconciliation r join org.organization o on o.org_key = r.org_key;
grant select on api.v_reconciliation to authenticated;

select audit.write_event('migration.warehouse', 'core', null, null, 'success',
  '{"milestone":4,"grain_source":"System Documentation 18.4 and 22.4 (closes D1, D2, D10)","contract":"v1.3",
    "deviations":["D22 cost may be NULL (require_unit_cost=false)","order status includes Processing (v1.3)",
                  "returns grain key uses source_return_line_id (v1.3)","missing channel loads as Unmapped (v1.3, 7.4)"]}'::jsonb,
  'system');
