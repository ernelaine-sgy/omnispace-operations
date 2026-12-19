-- Remove Super Admin MFA (aal2) enforcement so Super Admin writes work with standard login.

update app.system_settings
   set setting_value = 'false'::jsonb
 where setting_key = 'require_admin_mfa';

create or replace function app.admin_gate() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then
    raise exception 'UNAUTHENTICATED' using errcode = 'PT401';
  end if;
  if not app.has_role('super_admin') then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
end $$;
