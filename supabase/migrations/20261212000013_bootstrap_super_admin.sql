-- Milestone 2 / migration 13: one-time creation of the first Super Admin. Nobody can activate the first admin through
-- the API, so the project owner runs this with a database connection. Not executable by any API role, not in the api schema.
create function app.bootstrap_super_admin(p_email text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if exists (select 1 from app.profiles where role = 'super_admin' and is_active and archived_at is null) then
    raise exception 'BOOTSTRAP_ALREADY_DONE: an active Super Admin exists';
  end if;
  select id into v_id from auth.users where lower(email) = lower(p_email);
  if v_id is null then raise exception 'USER_NOT_FOUND: sign up first, then bootstrap'; end if;
  insert into app.profiles (id, role, is_active) values (v_id, 'super_admin', true)
  on conflict (id) do update set role = 'super_admin', is_active = true, archived_at = null;
  perform audit.write_event('user.bootstrap_super_admin', 'app.profiles', v_id::text, null, 'success', '{}'::jsonb, 'system');
  return v_id;
end $$;
revoke all on function app.bootstrap_super_admin(text) from public, anon, authenticated;
