-- Milestone 1 / migration 3: system settings with allow-listed, validated keys.
create function app.touch_updated_at() returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

create function app._int_between(v jsonb, lo numeric, hi numeric) returns boolean
language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(v) = 'number'
              then ((v #>> '{}')::numeric = trunc((v #>> '{}')::numeric))
                   and (v #>> '{}')::numeric between lo and hi
              else false end $$;

create function app._num_between(v jsonb, lo numeric, hi numeric) returns boolean
language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(v) = 'number'
              then (v #>> '{}')::numeric between lo and hi
              else false end $$;

-- Unknown keys are rejected (allow-list). Values are typed and range-checked.
create function app.validate_setting(p_key text, p_value jsonb) returns boolean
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
    else false end $$;

create table app.system_settings (
  setting_key   text primary key,
  setting_value jsonb not null,
  updated_by    uuid references auth.users (id) on delete set null,
  updated_at    timestamptz not null default now(),
  constraint system_settings_valid check (app.validate_setting(setting_key, setting_value))
);
comment on table app.system_settings is 'Super Admin-managed settings. Keys are allow-listed by app.validate_setting().';
create index system_settings_updated_by_idx on app.system_settings (updated_by);
create trigger trg_touch_updated_at before update on app.system_settings
  for each row execute function app.touch_updated_at();
alter table app.system_settings enable row level security;

revoke all on function app.touch_updated_at(), app._int_between(jsonb,numeric,numeric),
  app._num_between(jsonb,numeric,numeric), app.validate_setting(text,jsonb) from public, anon, authenticated;
grant execute on function app.validate_setting(text,jsonb), app._int_between(jsonb,numeric,numeric),
  app._num_between(jsonb,numeric,numeric) to omnispace_worker;
grant select on app.system_settings to omnispace_worker;
