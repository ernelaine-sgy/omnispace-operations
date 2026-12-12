-- Milestone 3 / migration 15: source-system registry. One row per operational system OmniSpace reads from.
-- Facts only: each seeded row points at an adapter that exists in the approved baseline. Transport, endpoint and
-- credentials stay on org.org_connection and remain undecided (D3). Capabilities stay in org.org_capability (from meta).
create table org.source_system (
  source_system_key smallint generated always as identity primary key,
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  system_code       text not null unique check (system_code ~ '^[A-Z][A-Z0-9_]{1,31}$'),
  system_name       text not null check (length(btrim(system_name)) > 0),
  adapter_ref       text,                                     -- where the approved adapter lives (baseline path)
  contract_version  text check (contract_version ~ '^1\.\d+$'),
  approval_status   text not null check (approval_status in ('approved','provisional','pending')),
  is_active         boolean not null default false,
  notes             text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint source_system_active_needs_contract check (not is_active or (contract_version is not null and adapter_ref is not null))
);
create index source_system_org_idx on org.source_system (org_key);
create trigger trg_touch_updated_at before update on org.source_system
  for each row execute function app.touch_updated_at();
create trigger trg_forbid_pending_org before insert or update of org_key on org.source_system
  for each row execute function org.forbid_pending_org();
alter table org.source_system enable row level security;

-- Seeded INACTIVE: nothing may sync until D3 (transport) is decided and the connection is configured.
insert into org.source_system (org_key, system_code, system_name, adapter_ref, contract_version, approval_status, notes)
select o.org_key, v.code, v.name, v.ref, '1.3', v.status, v.notes
from (values
  ('PSG',  'PSG_PROGEAR',  'ProGear operational database',    'baseline/approved_baseline/task2_progear_v1.3', 'provisional',
   'Adapter approved in baseline (92/92 tests). Organization code PSG is provisionally approved.'),
  ('KPOP', 'KPOP_HAVEN',   'KpopHAVEN operational database',  'baseline/approved_baseline/task2_kpop_v1.3',    'approved',
   'Adapter approved in baseline (96/96 tests). Cost is not tracked by this source (cost_basis = not_tracked).')
) as v(org_code, code, name, ref, status, notes)
join org.organization o on o.org_code = v.org_code;

grant select on org.source_system to omnispace_worker;

select audit.write_event('migration.source_system_registry', 'org.source_system', null, null, 'success',
  '{"seeded":["PSG_PROGEAR","KPOP_HAVEN"],"active":false,"zpu":"none (pending)"}'::jsonb, 'system');
