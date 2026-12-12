-- Milestone 2 / migration 12: the ONLY surface the browser can reach (api schema). Views are security_invoker so RLS
-- still applies; RPCs are SECURITY DEFINER with a pinned search_path and write one audit event per admin action.
create view api.v_organizations with (security_invoker = true) as
  select org_key, org_code, org_name, industry, hq_city, is_active from org.organization;

create view api.v_org_connections with (security_invoker = true) as
  select c.org_key, o.org_code, c.transport, c.schedule_minutes, c.is_enabled, c.status,
         c.last_success_at, c.last_check_at, c.last_check_result
  from org.org_connection c join org.organization o on o.org_key = c.org_key;

create view api.v_audit_log with (security_invoker = true) as
  select id, occurred_at, actor_id, actor_type, org_key, action, entity, entity_id, result, details, request_id
  from audit.audit_log;

create function api.whoami() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then jsonb_build_object('authenticated', false)
    else coalesce(
      (select jsonb_build_object('authenticated', true, 'user_id', p.id, 'role', p.role,
                                 'is_active', (p.is_active and p.archived_at is null),
                                 'aal', coalesce((select auth.jwt()) ->> 'aal', ''))
         from app.profiles p where p.id = (select auth.uid())),
      jsonb_build_object('authenticated', true, 'user_id', (select auth.uid()), 'role', null, 'is_active', false))
  end $$;

create function api.list_users()
returns table (id uuid, email text, full_name text, role text, is_active boolean,
               archived_at timestamptz, created_at timestamptz, last_sign_in_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  return query
    select p.id, u.email::text, p.full_name, p.role, p.is_active, p.archived_at, p.created_at, u.last_sign_in_at
    from app.profiles p join auth.users u on u.id = p.id order by p.created_at;
end $$;

create function api.update_my_preferences(
  p_full_name text default null, p_display_currency text default null, p_theme text default null,
  p_timezone text default null, p_default_date_range text default null
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  update app.profiles set
    full_name          = coalesce(p_full_name, full_name),
    display_currency   = coalesce(p_display_currency, display_currency),
    theme              = coalesce(p_theme, theme),
    timezone           = coalesce(p_timezone, timezone),
    default_date_range = coalesce(p_default_date_range, default_date_range)
  where id = (select auth.uid());
end $$;

-- A Super Admin cannot change their own role or activation, so the acting admin always remains an active Super Admin
-- and the system can never be left without one through these functions.
create function api.admin_set_user_active(p_user uuid, p_active boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.admin_gate();
  if p_user = (select auth.uid()) then raise exception 'CANNOT_MODIFY_SELF' using errcode = 'PT403'; end if;
  update app.profiles set is_active = p_active where id = p_user;
  if not found then raise exception 'USER_NOT_FOUND' using errcode = 'PT404'; end if;
  perform audit.write_event(case when p_active then 'user.activated' else 'user.deactivated' end,
                            'app.profiles', p_user::text, null, 'success', '{}'::jsonb);
end $$;

create function api.admin_set_user_role(p_user uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old text;
begin
  perform app.admin_gate();
  if p_role is null or p_role not in ('executive','super_admin') then raise exception 'INVALID_ROLE' using errcode = 'PT400'; end if;
  if p_user = (select auth.uid()) then raise exception 'CANNOT_MODIFY_SELF' using errcode = 'PT403'; end if;
  select role into v_old from app.profiles where id = p_user;
  if not found then raise exception 'USER_NOT_FOUND' using errcode = 'PT404'; end if;
  update app.profiles set role = p_role where id = p_user;
  perform audit.write_event('user.role_changed', 'app.profiles', p_user::text, null, 'success',
                            jsonb_build_object('old', v_old, 'new', p_role));
end $$;

create function api.admin_update_setting(p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old jsonb;
begin
  perform app.admin_gate();
  if not app.validate_setting(p_key, p_value) then raise exception 'INVALID_SETTING' using errcode = 'PT400'; end if;
  select setting_value into v_old from app.system_settings where setting_key = p_key;
  insert into app.system_settings (setting_key, setting_value, updated_by) values (p_key, p_value, (select auth.uid()))
  on conflict (setting_key) do update set setting_value = excluded.setting_value, updated_by = excluded.updated_by;
  perform audit.write_event('setting.updated', 'app.system_settings', p_key, null, 'success',
                            jsonb_build_object('key', p_key, 'old', v_old, 'new', p_value));
end $$;

revoke all on function api.whoami(), api.list_users(),
  api.update_my_preferences(text,text,text,text,text), api.admin_set_user_active(uuid,boolean),
  api.admin_set_user_role(uuid,text), api.admin_update_setting(text,jsonb) from public, anon, authenticated;
grant execute on function api.whoami(), api.list_users(),
  api.update_my_preferences(text,text,text,text,text), api.admin_set_user_active(uuid,boolean),
  api.admin_set_user_role(uuid,text), api.admin_update_setting(text,jsonb) to authenticated;
grant select on api.v_organizations, api.v_org_connections, api.v_audit_log to authenticated;
