-- Milestone 2 / migration 8: adds the `require_admin_mfa` setting (default true).
-- Super Admin write actions require an aal2 (MFA) session while this is true. The switch exists so a developer
-- can work before TOTP is enrolled; changing it through the API itself requires aal2.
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
    when 'require_admin_mfa'            then jsonb_typeof(p_value) = 'boolean'
    else false end $$;

insert into app.system_settings (setting_key, setting_value) values ('require_admin_mfa', 'true');
