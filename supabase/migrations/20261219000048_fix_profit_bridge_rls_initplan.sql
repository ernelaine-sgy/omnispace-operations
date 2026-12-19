-- Optimize org-scoped RLS policies so Postgres evaluates role/org helpers once per query (InitPlan)
-- instead of per row, preventing statement timeouts on api.profit_bridge_v1.

drop policy if exists active_read on core.fact_sales_line;
create policy active_read on core.fact_sales_line for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

drop policy if exists active_read on core.fact_returns;
create policy active_read on core.fact_returns for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

drop policy if exists active_read on core.dim_product;
create policy active_read on core.dim_product for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

drop policy if exists active_read on core.dim_category;
create policy active_read on core.dim_category for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

drop policy if exists active_read on core.dim_customer;
create policy active_read on core.dim_customer for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

drop policy if exists organization_select on org.organization;
create policy organization_select on org.organization for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));
