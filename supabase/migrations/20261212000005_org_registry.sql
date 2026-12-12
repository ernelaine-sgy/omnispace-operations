-- Milestone 1 / migration 5: organization registry and connection configuration.
create table org.organization (
  org_key    smallint generated always as identity primary key,
  org_code   text not null unique check (org_code ~ '^[A-Z][A-Z0-9_]{1,15}$'),  -- must equal the adapter's meta.organization_code
  org_name   text not null check (length(btrim(org_name)) > 0),
  industry   text,
  hq_city    text,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger trg_touch_updated_at before update on org.organization
  for each row execute function app.touch_updated_at();

-- One row per organization. Holds a Vault secret ID, never a secret. Cursors live in integration.entity_cursor (M3, D5).
create table org.org_connection (
  org_key          smallint primary key references org.organization (org_key) on delete restrict,
  transport        text not null default 'undecided' check (transport in ('undecided','pg_direct','data_api')),  -- D3
  endpoint         text,
  vault_secret_id  uuid,
  schedule_minutes integer not null default 60  check (schedule_minutes between 5 and 1440),
  overlap_seconds  integer not null default 600 check (overlap_seconds between 0 and 86400),
  is_enabled       boolean not null default false,
  status           text not null default 'never_synced' check (status in ('never_synced','ok','stale','failed','paused')),
  last_success_at  timestamptz,
  last_check_at    timestamptz,
  last_check_result text check (last_check_result in ('ok','failed')),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  -- A connection cannot be switched on until it is fully configured.
  constraint org_connection_enable_requires_config check
    (not is_enabled or (endpoint is not null and vault_secret_id is not null and transport <> 'undecided'))
);
create trigger trg_touch_updated_at before update on org.org_connection
  for each row execute function app.touch_updated_at();

-- History of what each adapter's meta endpoint reported. Capabilities are data, not code.
create table org.org_capability (
  org_key              smallint not null references org.organization (org_key) on delete restrict,
  captured_at          timestamptz not null default now(),
  contract_version     text not null check (contract_version ~ '^1\.\d+$'),
  timezone             text not null,
  currency_code        char(3) not null,
  order_time_precision text not null check (order_time_precision in ('datetime','date')),
  tax_basis            text not null check (tax_basis in ('exclusive','inclusive','not_tracked')),
  supports             jsonb not null check (supports ?& array['returns','expenses','targets','inventory_history','channel']),
  primary key (org_key, captured_at)
);

create table org.connection_check (
  id         bigint generated always as identity primary key,
  org_key    smallint not null references org.organization (org_key) on delete restrict,
  checked_at timestamptz not null default now(),
  result     text not null check (result in ('ok','failed')),
  detail     text,
  latency_ms integer check (latency_ms >= 0)
);
create index connection_check_org_time_idx on org.connection_check (org_key, checked_at desc);

alter table audit.audit_log add constraint audit_log_org_fk
  foreign key (org_key) references org.organization (org_key) on delete restrict;

alter table org.organization     enable row level security;
alter table org.org_connection   enable row level security;
alter table org.org_capability   enable row level security;
alter table org.connection_check enable row level security;

grant select on org.organization, org.org_connection to omnispace_worker;
grant update (status, last_success_at, last_check_at, last_check_result) on org.org_connection to omnispace_worker;
grant insert on org.org_capability, org.connection_check to omnispace_worker;
