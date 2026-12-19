-- Phase 2 / migration 43: Store accounts (single-org RLS), Account Monitoring, Collaboration & Data Requests,
-- Data Quality Issues, and Risk & Compliance.
--
-- Decisions locked by owner (2026-12-19):
--   * Store accounts (`store_user`) are scoped to a single org_key and start inactive until Super Admin approves.
--   * Super Admin retains current access for now (strict business-figure separation can be toggled later).

-- ================================================================
-- 1. Store Accounts & Organization-Scoped RLS
-- ================================================================
alter table app.profiles
  add column if not exists org_key smallint references org.organization (org_key) on delete restrict;

alter table app.profiles drop constraint if exists profiles_role_check;
alter table app.profiles
  add constraint profiles_role_check check (role in ('executive', 'super_admin', 'store_user'));

alter table app.profiles drop constraint if exists profiles_store_user_org;
alter table app.profiles
  add constraint profiles_store_user_org check (role <> 'store_user' or org_key is not null);

create index if not exists profiles_org_key_idx on app.profiles (org_key) where org_key is not null;

-- Returns caller's org_key if active store_user, null otherwise.
create or replace function app.user_org_key() returns smallint
language sql stable security definer set search_path = '' as $$
  select p.org_key
    from app.profiles p
   where p.id = (select auth.uid())
     and p.is_active
     and p.archived_at is null
     and p.role = 'store_user'
$$;

-- True when caller is active super_admin/executive, OR active store_user for p_org.
create or replace function app.can_access_org(p_org smallint) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
      from app.profiles p
     where p.id = (select auth.uid())
       and p.is_active
       and p.archived_at is null
       and (
         p.role in ('super_admin', 'executive')
         or (p.role = 'store_user' and p.org_key = p_org)
       )
  )
$$;

revoke all on function app.user_org_key(), app.can_access_org(smallint) from public, anon;
grant execute on function app.user_org_key(), app.can_access_org(smallint) to authenticated;

-- Update api.whoami() to expose org_key and org_code for store_user accounts.
create or replace function api.whoami() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then jsonb_build_object('authenticated', false)
    else coalesce(
      (select jsonb_build_object(
         'authenticated', true,
         'user_id', p.id,
         'role', p.role,
         'org_key', p.org_key,
         'org_code', o.org_code,
         'is_active', (p.is_active and p.archived_at is null),
         'aal', coalesce((select auth.jwt()) ->> 'aal', ''),
         'full_name', p.full_name,
         'preferences', jsonb_build_object(
           'display_currency', p.display_currency,
           'theme', p.theme,
           'timezone', p.timezone,
           'default_date_range', p.default_date_range
         )
       )
       from app.profiles p
       left join org.organization o on o.org_key = p.org_key
       where p.id = (select auth.uid())),
      jsonb_build_object('authenticated', true, 'user_id', (select auth.uid()), 'role', null, 'is_active', false))
  end
$$;

-- Update list_users and add Super Admin Account Monitoring RPC (includes MFA status without business figures).
drop function if exists api.list_users();
create or replace function api.list_users()
returns table (
  id uuid, email text, full_name text, role text, org_key smallint, org_code text,
  is_active boolean, archived_at timestamptz, created_at timestamptz, last_sign_in_at timestamptz
)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.has_role('super_admin') or app.has_role('executive')) then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  return query
    select p.id, u.email::text, p.full_name, p.role, p.org_key, o.org_code,
           p.is_active, p.archived_at, p.created_at, u.last_sign_in_at
      from app.profiles p
      join auth.users u on u.id = p.id
      left join org.organization o on o.org_key = p.org_key
     order by p.created_at;
end $$;

create or replace function api.admin_list_account_monitoring()
returns table (
  id uuid, email text, full_name text, role text, org_key smallint, org_code text,
  is_active boolean, archived_at timestamptz, created_at timestamptz, last_sign_in_at timestamptz,
  mfa_enrolled boolean, mfa_factors_count int, recent_audit_count bigint, last_audit_at timestamptz
)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.has_role('super_admin') then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  return query
    select p.id, u.email::text, p.full_name, p.role, p.org_key, o.org_code,
           p.is_active, p.archived_at, p.created_at, u.last_sign_in_at,
           exists (select 1 from auth.mfa_factors f where f.user_id = p.id and f.status = 'verified') as mfa_enrolled,
           (select count(*)::int from auth.mfa_factors f where f.user_id = p.id and f.status = 'verified') as mfa_factors_count,
           (select count(*) from audit.audit_log a where a.actor_id = p.id and a.occurred_at >= now() - interval '30 days') as recent_audit_count,
           (select max(a.occurred_at) from audit.audit_log a where a.actor_id = p.id) as last_audit_at
      from app.profiles p
      join auth.users u on u.id = p.id
      left join org.organization o on o.org_key = p.org_key
     order by p.created_at;
end $$;

create or replace function api.admin_set_user_role(p_user uuid, p_role text, p_org_code text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_old text;
  v_org smallint := null;
begin
  perform app.admin_gate();
  if p_role is null or p_role not in ('executive', 'super_admin', 'store_user') then
    raise exception 'INVALID_ROLE' using errcode = 'PT400';
  end if;
  if p_user = (select auth.uid()) then
    raise exception 'CANNOT_MODIFY_SELF' using errcode = 'PT403';
  end if;
  if p_role = 'store_user' then
    if p_org_code is null then raise exception 'ORG_REQUIRED_FOR_STORE_USER' using errcode = 'PT400'; end if;
    select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
    if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  end if;
  select role into v_old from app.profiles where id = p_user;
  if not found then raise exception 'USER_NOT_FOUND' using errcode = 'PT404'; end if;
  update app.profiles set role = p_role, org_key = v_org where id = p_user;
  perform audit.write_event('user.role_changed', 'app.profiles', p_user::text, v_org, 'success',
                            jsonb_build_object('old', v_old, 'new', p_role, 'org_code', p_org_code));
end $$;

revoke all on function api.list_users(), api.admin_list_account_monitoring(), api.admin_set_user_role(uuid, text, text) from public, anon;
grant execute on function api.list_users(), api.admin_list_account_monitoring(), api.admin_set_user_role(uuid, text, text) to authenticated;

-- Tighten org-scoped RLS policies so store_user only sees their own organization.
drop policy if exists organization_select on org.organization;
create policy organization_select on org.organization for select to authenticated
  using ((select app.can_access_org(org_key)));

drop policy if exists org_connection_select on org.org_connection;
create policy org_connection_select on org.org_connection for select to authenticated
  using ((select app.can_access_org(org_key)));

drop policy if exists org_capability_select on org.org_capability;
create policy org_capability_select on org.org_capability for select to authenticated
  using ((select app.can_access_org(org_key)));

drop policy if exists connection_check_select on org.connection_check;
create policy connection_check_select on org.connection_check for select to authenticated
  using ((select app.can_access_org(org_key)));

do $$ declare t text; begin
  foreach t in array array[
    'core.dim_customer','core.dim_category','core.dim_product',
    'core.fact_sales_line','core.fact_returns','core.fact_inventory_snapshot',
    'core.fact_expenses','core.fact_targets','core.fact_adjustment',
    'core.source_control_total','integration.reconciliation'
  ] loop
    execute format('drop policy if exists active_read on %s', t);
    execute format('create policy active_read on %s for select to authenticated using ((select app.can_access_org(org_key)))', t);
  end loop;
end $$;

-- ================================================================
-- 2. Collaboration & Data Requests (collab schema)
-- ================================================================
create schema if not exists collab;
revoke all on schema collab from public;
grant usage on schema collab to authenticated;

create table if not exists collab.thread (
  thread_id   bigint generated always as identity primary key,
  org_key     smallint not null references org.organization (org_key) on delete restrict,
  title       text not null check (length(btrim(title)) between 3 and 200),
  category    text not null default 'general' check (category in ('general','data_quality','operations','compliance')),
  status      text not null default 'open' check (status in ('open','resolved','closed')),
  created_by  uuid not null references auth.users (id) on delete restrict,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists collab_thread_org_idx on collab.thread (org_key, status, updated_at desc);

create table if not exists collab.message (
  message_id  bigint generated always as identity primary key,
  thread_id   bigint not null references collab.thread (thread_id) on delete cascade,
  author_id   uuid not null references auth.users (id) on delete restrict,
  body        text not null check (length(btrim(body)) between 1 and 4000),
  created_at  timestamptz not null default now()
);
create index if not exists collab_message_thread_idx on collab.message (thread_id, created_at asc);

create table if not exists collab.shared_document (
  doc_id       bigint generated always as identity primary key,
  org_key      smallint not null references org.organization (org_key) on delete restrict,
  thread_id    bigint references collab.thread (thread_id) on delete set null,
  title        text not null check (length(btrim(title)) between 1 and 200),
  storage_path text not null check (length(btrim(storage_path)) between 3 and 400),
  mime_type    text not null default 'application/octet-stream',
  byte_size    bigint not null default 0 check (byte_size >= 0),
  uploaded_by  uuid not null references auth.users (id) on delete restrict,
  created_at   timestamptz not null default now()
);
create index if not exists collab_doc_org_idx on collab.shared_document (org_key, created_at desc);

create table if not exists collab.data_request (
  request_id      bigint generated always as identity primary key,
  org_key         smallint not null references org.organization (org_key) on delete restrict,
  title           text not null check (length(btrim(title)) between 3 and 200),
  description     text not null check (length(btrim(description)) between 3 and 2000),
  request_type    text not null default 'other' check (request_type in ('backfill','correction','new_field','document','other')),
  status          text not null default 'requested' check (status in ('requested','approved','in_progress','fulfilled','rejected')),
  requested_by    uuid not null references auth.users (id) on delete restrict,
  approved_by     uuid references auth.users (id) on delete restrict,
  fulfilled_by    uuid references auth.users (id) on delete restrict,
  due_date        date,
  resolution_note text check (resolution_note is null or length(resolution_note) <= 1000),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists collab_data_req_org_idx on collab.data_request (org_key, status, created_at desc);

alter table collab.thread enable row level security;
alter table collab.message enable row level security;
alter table collab.shared_document enable row level security;
alter table collab.data_request enable row level security;

grant select on collab.thread, collab.message, collab.shared_document, collab.data_request to authenticated;

create policy thread_select on collab.thread for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy message_select on collab.message for select to authenticated
  using (exists (select 1 from collab.thread t where t.thread_id = collab.message.thread_id and (select app.can_access_org(t.org_key))));
create policy doc_select on collab.shared_document for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy data_req_select on collab.data_request for select to authenticated
  using ((select app.can_access_org(org_key)));

create or replace view api.v_collab_threads with (security_invoker = true) as
  select t.thread_id, t.org_key, o.org_code, o.org_name, t.title, t.category, t.status,
         t.created_by, p.full_name as created_by_name, t.created_at, t.updated_at,
         (select count(*) from collab.message m where m.thread_id = t.thread_id) as message_count
    from collab.thread t
    join org.organization o on o.org_key = t.org_key
    left join app.profiles p on p.id = t.created_by;

create or replace view api.v_collab_messages with (security_invoker = true) as
  select m.message_id, m.thread_id, m.author_id, p.full_name as author_name, p.role as author_role,
         m.body, m.created_at
    from collab.message m
    left join app.profiles p on p.id = m.author_id;

create or replace view api.v_shared_documents with (security_invoker = true) as
  select d.doc_id, d.org_key, o.org_code, d.thread_id, d.title, d.storage_path, d.mime_type, d.byte_size,
         d.uploaded_by, p.full_name as uploaded_by_name, d.created_at
    from collab.shared_document d
    join org.organization o on o.org_key = d.org_key
    left join app.profiles p on p.id = d.uploaded_by;

create or replace view api.v_data_requests with (security_invoker = true) as
  select r.request_id, r.org_key, o.org_code, o.org_name, r.title, r.description, r.request_type, r.status,
         r.requested_by, pr.full_name as requested_by_name, r.approved_by, r.fulfilled_by,
         r.due_date, r.resolution_note, r.created_at, r.updated_at
    from collab.data_request r
    join org.organization o on o.org_key = r.org_key
    left join app.profiles pr on pr.id = r.requested_by;

grant select on api.v_collab_threads, api.v_collab_messages, api.v_shared_documents, api.v_data_requests to authenticated;

create or replace function api.create_collab_thread(p_org_code text, p_title text, p_category text, p_body text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_tid bigint;
begin
  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  if not app.can_access_org(v_org) then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  insert into collab.thread (org_key, title, category, created_by)
  values (v_org, btrim(p_title), coalesce(nullif(btrim(p_category), ''), 'general'), (select auth.uid()))
  returning thread_id into v_tid;
  insert into collab.message (thread_id, author_id, body)
  values (v_tid, (select auth.uid()), btrim(p_body));
  perform audit.write_event('collab.thread_created', 'collab.thread', v_tid::text, v_org, 'success', jsonb_build_object('title', p_title));
  return v_tid;
end $$;

create or replace function api.post_collab_message(p_thread_id bigint, p_body text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_mid bigint;
begin
  select org_key into v_org from collab.thread where thread_id = p_thread_id;
  if v_org is null then raise exception 'THREAD_NOT_FOUND' using errcode = 'PT404'; end if;
  if not app.can_access_org(v_org) then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  insert into collab.message (thread_id, author_id, body)
  values (p_thread_id, (select auth.uid()), btrim(p_body))
  returning message_id into v_mid;
  update collab.thread set updated_at = now() where thread_id = p_thread_id;
  return v_mid;
end $$;

create or replace function api.create_data_request(
  p_org_code text, p_title text, p_description text, p_request_type text default 'other', p_due_date date default null
) returns bigint language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_rid bigint;
begin
  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  if not app.can_access_org(v_org) then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  insert into collab.data_request (org_key, title, description, request_type, requested_by, due_date)
  values (v_org, btrim(p_title), btrim(p_description), coalesce(nullif(btrim(p_request_type), ''), 'other'), (select auth.uid()), p_due_date)
  returning request_id into v_rid;
  perform audit.write_event('collab.data_request_created', 'collab.data_request', v_rid::text, v_org, 'success', jsonb_build_object('title', p_title));
  return v_rid;
end $$;

create or replace function api.update_data_request_status(p_request_id bigint, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_org smallint;
begin
  select org_key into v_org from collab.data_request where request_id = p_request_id;
  if v_org is null then raise exception 'REQUEST_NOT_FOUND' using errcode = 'PT404'; end if;
  if not app.can_access_org(v_org) then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  if p_status in ('approved', 'rejected') and not (app.has_role('super_admin') or app.has_role('executive')) then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  update collab.data_request
     set status = p_status,
         approved_by = case when p_status = 'approved' then (select auth.uid()) else approved_by end,
         fulfilled_by = case when p_status = 'fulfilled' then (select auth.uid()) else fulfilled_by end,
         resolution_note = coalesce(nullif(btrim(p_note), ''), resolution_note),
         updated_at = now()
   where request_id = p_request_id;
  perform audit.write_event('collab.data_request_updated', 'collab.data_request', p_request_id::text, v_org, 'success', jsonb_build_object('status', p_status));
end $$;

revoke all on function api.create_collab_thread(text, text, text, text), api.post_collab_message(bigint, text),
  api.create_data_request(text, text, text, text, date), api.update_data_request_status(bigint, text, text) from public, anon;
grant execute on function api.create_collab_thread(text, text, text, text), api.post_collab_message(bigint, text),
  api.create_data_request(text, text, text, text, date), api.update_data_request_status(bigint, text, text) to authenticated;

-- ================================================================
-- 3. Data Quality Issues & Risk / Compliance (governance schema)
-- ================================================================
create schema if not exists governance;
revoke all on schema governance from public;
grant usage on schema governance to authenticated;

create table if not exists governance.dq_issue (
  issue_id        bigint generated always as identity primary key,
  org_key         smallint not null references org.organization (org_key) on delete restrict,
  source_type     text not null check (source_type in ('quarantine','reconciliation','freshness','manual')),
  source_ref      text,
  title           text not null check (length(btrim(title)) between 3 and 200),
  description     text not null check (length(btrim(description)) between 3 and 2000),
  severity        text not null default 'medium' check (severity in ('critical','high','medium','low')),
  affected_count  int not null default 0 check (affected_count >= 0),
  status          text not null default 'open' check (status in ('open','investigating','resolved','wont_fix')),
  owner_id        uuid references auth.users (id) on delete set null,
  due_date        date,
  resolution_note text check (resolution_note is null or length(resolution_note) <= 1000),
  created_by      uuid references auth.users (id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists dq_issue_org_idx on governance.dq_issue (org_key, status, severity);

create table if not exists governance.risk_item (
  risk_id         bigint generated always as identity primary key,
  org_key         smallint references org.organization (org_key) on delete restrict,
  title           text not null check (length(btrim(title)) between 3 and 200),
  category        text not null check (category in ('security','data_integrity','availability','compliance','operational')),
  likelihood      smallint not null check (likelihood between 1 and 5),
  impact          smallint not null check (impact between 1 and 5),
  score           smallint generated always as (likelihood * impact) stored,
  status          text not null default 'open' check (status in ('open','mitigating','accepted','closed')),
  mitigation_plan text,
  owner_id        uuid references auth.users (id) on delete set null,
  review_date     date,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists risk_item_org_idx on governance.risk_item (org_key, status, score desc);

create table if not exists governance.control_check (
  control_id      bigint generated always as identity primary key,
  org_key         smallint references org.organization (org_key) on delete restrict,
  control_code    text not null unique check (control_code ~ '^[A-Z0-9_-]{2,40}$'),
  title           text not null check (length(btrim(title)) between 3 and 200),
  status          text not null default 'pass' check (status in ('pass','warn','fail')),
  evidence        text,
  last_checked_at timestamptz not null default now(),
  checked_by      uuid references auth.users (id) on delete set null
);

-- Seed baseline compliance controls
insert into governance.control_check (control_code, title, status, evidence) values
  ('MFA_SUPER_ADMIN', 'Require TOTP MFA (aal2) for Super Admin writes', 'pass', 'Enforced via app.admin_gate() and require_admin_mfa.'),
  ('TENANT_RLS', 'Database-enforced store isolation (RLS)', 'pass', 'Enforced via app.can_access_org(org_key).'),
  ('VAULT_SECRETS', 'Source sync credentials stored in Supabase Vault', 'pass', 'integration.connection_credentials restricted to omnispace_worker.'),
  ('AUDIT_IMMUTABLE', 'Append-only audit log for admin & governance writes', 'pass', 'audit.audit_log blocks UPDATE/DELETE/TRUNCATE.')
on conflict (control_code) do nothing;

alter table governance.dq_issue enable row level security;
alter table governance.risk_item enable row level security;
alter table governance.control_check enable row level security;

grant select on governance.dq_issue, governance.risk_item, governance.control_check to authenticated;

create policy dq_issue_select on governance.dq_issue for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy risk_item_select on governance.risk_item for select to authenticated
  using (org_key is null and (select app.is_active()) or (org_key is not null and (select app.can_access_org(org_key))));
create policy control_check_select on governance.control_check for select to authenticated
  using (org_key is null and (select app.is_active()) or (org_key is not null and (select app.can_access_org(org_key))));

create or replace view api.v_dq_issues with (security_invoker = true) as
  select i.issue_id, i.org_key, o.org_code, o.org_name, i.source_type, i.source_ref,
         i.title, i.description, i.severity, i.affected_count, i.status,
         i.owner_id, po.full_name as owner_name, i.due_date, i.resolution_note, i.created_at, i.updated_at
    from governance.dq_issue i
    join org.organization o on o.org_key = i.org_key
    left join app.profiles po on po.id = i.owner_id;

create or replace view api.v_risk_register with (security_invoker = true) as
  select r.risk_id, r.org_key, o.org_code, r.title, r.category, r.likelihood, r.impact, r.score,
         r.status, r.mitigation_plan, r.owner_id, po.full_name as owner_name, r.review_date, r.created_at, r.updated_at
    from governance.risk_item r
    left join org.organization o on o.org_key = r.org_key
    left join app.profiles po on po.id = r.owner_id;

create or replace view api.v_control_checks with (security_invoker = true) as
  select c.control_id, c.org_key, o.org_code, c.control_code, c.title, c.status, c.evidence, c.last_checked_at
    from governance.control_check c
    left join org.organization o on o.org_key = c.org_key;

create or replace view api.v_compliance_summary with (security_invoker = true) as
  select count(*)::int as total_controls,
         count(*) filter (where status = 'pass')::int as passed_controls,
         count(*) filter (where status = 'warn')::int as warning_controls,
         count(*) filter (where status = 'fail')::int as failed_controls,
         case when count(*) = 0 then 100
              else round(100.0 * count(*) filter (where status = 'pass') / count(*), 1) end as compliance_score_pct
    from governance.control_check;

grant select on api.v_dq_issues, api.v_risk_register, api.v_control_checks, api.v_compliance_summary to authenticated;

create or replace function api.admin_create_dq_issue(
  p_org_code text, p_source_type text, p_title text, p_description text,
  p_severity text default 'medium', p_affected_count int default 0, p_due_date date default null
) returns bigint language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_id bigint;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  insert into governance.dq_issue (org_key, source_type, title, description, severity, affected_count, due_date, created_by)
  values (v_org, p_source_type, btrim(p_title), btrim(p_description), p_severity, greatest(coalesce(p_affected_count, 0), 0), p_due_date, (select auth.uid()))
  returning issue_id into v_id;
  perform audit.write_event('governance.dq_issue_created', 'governance.dq_issue', v_id::text, v_org, 'success', jsonb_build_object('title', p_title));
  return v_id;
end $$;

create or replace function api.admin_update_dq_issue(p_issue_id bigint, p_status text, p_owner_id uuid default null, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_org smallint;
begin
  perform app.admin_gate();
  select org_key into v_org from governance.dq_issue where issue_id = p_issue_id;
  if v_org is null then raise exception 'ISSUE_NOT_FOUND' using errcode = 'PT404'; end if;
  update governance.dq_issue
     set status = coalesce(p_status, status),
         owner_id = coalesce(p_owner_id, owner_id),
         resolution_note = coalesce(nullif(btrim(p_note), ''), resolution_note),
         updated_at = now()
   where issue_id = p_issue_id;
  perform audit.write_event('governance.dq_issue_updated', 'governance.dq_issue', p_issue_id::text, v_org, 'success', jsonb_build_object('status', p_status));
end $$;

create or replace function api.admin_create_risk_item(
  p_org_code text, p_title text, p_category text, p_likelihood smallint, p_impact smallint, p_mitigation_plan text default null
) returns bigint language plpgsql security definer set search_path = '' as $$
declare v_org smallint := null; v_id bigint;
begin
  perform app.admin_gate();
  if p_org_code is not null and btrim(p_org_code) <> '' then
    select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
    if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  end if;
  insert into governance.risk_item (org_key, title, category, likelihood, impact, mitigation_plan)
  values (v_org, btrim(p_title), p_category, p_likelihood, p_impact, nullif(btrim(p_mitigation_plan), ''))
  returning risk_id into v_id;
  perform audit.write_event('governance.risk_created', 'governance.risk_item', v_id::text, v_org, 'success', jsonb_build_object('title', p_title));
  return v_id;
end $$;

revoke all on function api.admin_create_dq_issue(text, text, text, text, text, int, date),
  api.admin_update_dq_issue(bigint, text, uuid, text),
  api.admin_create_risk_item(text, text, text, smallint, smallint, text) from public, anon;
grant execute on function api.admin_create_dq_issue(text, text, text, text, text, int, date),
  api.admin_update_dq_issue(bigint, text, uuid, text),
  api.admin_create_risk_item(text, text, text, smallint, smallint, text) to authenticated;
