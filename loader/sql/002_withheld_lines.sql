-- =====================================================================
-- OmniSpace warehouse: withheld lines in reconciliation (loader 0.2.0)
--
-- Runs after 001_warehouse.sql or 001_warehouse_supabase.sql, in the warehouse database only.
-- Additive and safe to run more than once. The loader works without it (it then reads withheld figures only
-- from control-total records and does not store them in the reconciliation tables).
--
-- Why: a store's control totals can count lines its adapter withholds (KpopHAVEN adapter 3.2 and later report
-- control totals on the source basis and list those lines in their operator view v_withheld). For each date:
--   control order_lines = warehouse Completed lines + withheld lines counted in control
--   control net_sales   = warehouse net sales      + those withheld lines' control_net_amount
--
-- Undo: drop table omnispace_wh.withheld_total;
--       alter table omnispace_wh.reconciliation drop column withheld_lines, drop column withheld_net_sales;
--       alter table omnispace_wh.reconciliation_history drop column withheld_lines, drop column withheld_net_sales;
-- =====================================================================

-- The store's latest per-date export of withheld lines, loaded with `import-withheld`. Each import replaces the
-- org's rows, so the table always holds one snapshot per org.
create table if not exists omnispace_wh.withheld_total (
  org_code           text not null references omnispace_wh.organization,
  control_date       date not null,
  withheld_lines     integer not null check (withheld_lines >= 0),
  withheld_net_sales numeric(14,2) not null check (withheld_net_sales >= 0),
  source_sha256      text not null,        -- of the imported file, to tell which export is loaded
  imported_at        timestamptz not null default now(),
  primary key (org_code, control_date)
);

alter table omnispace_wh.reconciliation
  add column if not exists withheld_lines integer not null default 0,
  add column if not exists withheld_net_sales numeric(14,2) not null default 0;
alter table omnispace_wh.reconciliation_history
  add column if not exists withheld_lines integer not null default 0,
  add column if not exists withheld_net_sales numeric(14,2) not null default 0;

-- Same hardening as 001_warehouse_supabase.sql: RLS on, nothing for the API roles (where they exist).
alter table omnispace_wh.withheld_total enable row level security;
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated'] loop
    if exists (select 1 from pg_roles where rolname = r) then
      execute format('revoke all on omnispace_wh.withheld_total from %I', r);
    end if;
  end loop;
end $$;
revoke all on omnispace_wh.withheld_total from public;
