-- Milestone 3 / migration 14: ZPU Computers PH as a PENDING registry record (approved by the project owner 2026-12-13).
-- Its organization code, adapter and capabilities are NOT approved (REVIEWED_FILE_STATUS.md items 3, 8, 12), so:
--   * the code is the placeholder 'ZPU_PENDING' (replaced once the code is approved after source inspection)
--   * industry and HQ city stay NULL (not documented; nothing is invented)
--   * no org_connection, no capability snapshot, no source system; a trigger makes that impossible while pending.

-- Registry approval state, from REVIEWED_FILE_STATUS.md item 8: "PSG is provisionally approved; KPOP is approved."
alter table org.organization
  add column registry_status text not null default 'approved'
    check (registry_status in ('approved','provisional','pending')),
  add column registry_note text;
alter table org.organization
  add constraint organization_pending_is_inactive check (registry_status <> 'pending' or not is_active);

update org.organization set registry_status = 'provisional',
       registry_note = 'Organization code provisionally approved (REVIEWED_FILE_STATUS.md item 8).'
 where org_code = 'PSG';

insert into org.organization (org_code, org_name, industry, hq_city, is_active, registry_status, registry_note)
values ('ZPU_PENDING', 'ZPU Computers PH', null, null, false, 'pending',
        'Development record. Organization code, adapter and capabilities not yet approved; source SQL awaits inspection. '
        || 'No connection, capabilities or synchronization may be configured while pending.');

-- Guard: nothing integration-related may reference a pending organization.
-- SECURITY DEFINER: an integrity check must see every row, whatever the caller's RLS visibility.
create function org.forbid_pending_org() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from org.organization o where o.org_key = new.org_key and o.registry_status = 'pending') then
    raise exception 'ORG_PENDING: organization % is pending approval; % cannot reference it', new.org_key, tg_table_name
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
revoke all on function org.forbid_pending_org() from public, anon, authenticated;

create trigger trg_forbid_pending_org before insert or update of org_key on org.org_connection
  for each row execute function org.forbid_pending_org();
create trigger trg_forbid_pending_org before insert or update of org_key on org.org_capability
  for each row execute function org.forbid_pending_org();

-- Executives see the approval state next to each organization (columns appended; existing columns unchanged).
create or replace view api.v_organizations with (security_invoker = true) as
  select org_key, org_code, org_name, industry, hq_city, is_active, registry_status, registry_note from org.organization;

select audit.write_event('migration.zpu_pending_record', 'org.organization', 'ZPU_PENDING', null, 'success',
  '{"registry_status":"pending","connection":"none","capabilities":"none","approved_by":"project owner, 2026-12-13"}'::jsonb, 'system');
