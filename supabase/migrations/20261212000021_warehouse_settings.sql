-- Milestone 4 / migration 21: settings the warehouse loader reads.
-- Decisions taken from the owner's System Documentation v1.0 (2026-12-13):
--   * reconciliation tolerance PHP 1.00 (section 22.6)            -> closes D12
--   * raw records kept 30 days (section 22.13, decision 3)        -> part of D20 (raw_record only)
-- One deliberate departure, recorded as D22 (docs/open-decisions.md, ADR 0006):
--   * require_unit_cost = false. Section 22.13 decision 1 says a sale line without cost is rejected. Contract v1.3
--     (chosen by the owner over section 20.8) allows cost_basis 'not_tracked' with a null cost, and KpopHAVEN records
--     no cost at all, so rejecting would load zero KpopHAVEN sales. Lines without cost are loaded with cost NULL
--     (never 0); COGS, gross profit and margin use only lines that have a cost. Setting this to true restores the
--     section 22.13 rule exactly: such lines go to quarantine with reason COST_REQUIRED.

-- Copied from the LATEST definition (migration 8), plus require_unit_cost.
create or replace function app.validate_setting(p_key text, p_value jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select case p_key
    when 'workspace_name'               then jsonb_typeof(p_value) = 'string' and length(btrim(p_value #>> '{}')) between 1 and 120
    when 'base_currency'                then p_value = '"PHP"'::jsonb
    when 'sync_interval_minutes'        then app._int_between(p_value, 5, 1440)
    when 'reconciliation_tolerance_php' then app._num_between(p_value, 0, 1000000000)
    when 'export_row_limit'             then app._int_between(p_value, 1, 10000000)
    when 'raw_retention_days'           then app._int_between(p_value, 1, 3650)
    when 'default_date_range'           then jsonb_typeof(p_value) = 'string' and (p_value #>> '{}') ~ '^[a-z0-9_]{1,32}$'
    when 'margin_good_pct'              then app._num_between(p_value, 0, 100)
    when 'margin_watch_pct'             then app._num_between(p_value, 0, 100)
    when 'return_rate_good_pct'         then app._num_between(p_value, 0, 100)
    when 'return_rate_watch_pct'        then app._num_between(p_value, 0, 100)
    when 'require_admin_mfa'            then jsonb_typeof(p_value) = 'boolean'      -- from migration 8; must be kept
    when 'require_unit_cost'            then jsonb_typeof(p_value) = 'boolean'
    else false end $$;

insert into app.system_settings (setting_key, setting_value) values
  ('reconciliation_tolerance_php', '1.00'),
  ('raw_retention_days',           '30'),
  ('require_unit_cost',            'false')
on conflict (setting_key) do nothing;

select audit.write_event('migration.warehouse_settings', 'app.system_settings', null, null, 'success',
  '{"reconciliation_tolerance_php":"1.00 (System Documentation 22.6)","raw_retention_days":"30 (22.13)",
    "require_unit_cost":"false (D22: deviation from 22.13 decision 1, owner delegated the choice 2026-12-13)"}'::jsonb,
  'system');
