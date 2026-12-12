-- Milestone 2 / migration 10: authorization helpers. SECURITY DEFINER so they can read profiles regardless of RLS;
-- they only ever answer about the CALLER (auth.uid()), never about an arbitrary user.
create function app.is_active() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.profiles p
                  where p.id = (select auth.uid()) and p.is_active and p.archived_at is null) $$;

create function app.has_role(p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.profiles p
                  where p.id = (select auth.uid()) and p.is_active and p.archived_at is null and p.role = p_role) $$;

-- Gate for every Super Admin write. Reads the live profile (so deactivation is immediate), then MFA if required.
create function app.admin_gate() returns void
language plpgsql stable security definer set search_path = '' as $$
declare v_mfa boolean;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.has_role('super_admin') then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  select coalesce((setting_value #>> '{}')::boolean, true) into v_mfa from app.system_settings where setting_key = 'require_admin_mfa';
  if coalesce(v_mfa, true) and coalesce((select auth.jwt()) ->> 'aal', '') <> 'aal2' then
    raise exception 'MFA_REQUIRED' using errcode = 'PT403';
  end if;
end $$;

revoke all on function app.is_active(), app.has_role(text), app.admin_gate() from public, anon, authenticated;
-- Policies call these as the signed-in user, so only the two read-only helpers are executable by authenticated.
grant execute on function app.is_active(), app.has_role(text) to authenticated;
grant usage on schema app, org, audit to authenticated;   -- schema names only; table access is granted table by table
