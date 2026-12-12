-- Milestone 2 / migration 9: user profiles. New accounts are INACTIVE Executives until a Super Admin activates them.
-- Authorization data lives here, never in JWT claims or user_metadata (a claim stays valid until the token refreshes).
create table app.profiles (
  id                 uuid primary key references auth.users (id) on delete cascade,
  full_name          text check (full_name is null or length(btrim(full_name)) between 1 and 120),
  role               text not null default 'executive' check (role in ('executive','super_admin')),
  is_active          boolean not null default false,
  archived_at        timestamptz,
  display_currency   char(3) not null default 'PHP' check (display_currency in ('PHP','USD')),
  theme              text not null default 'light' check (theme in ('light','dark')),
  timezone           text not null default 'Asia/Manila' check (length(timezone) between 1 and 64),
  default_date_range text not null default 'last_30_days' check (default_date_range ~ '^[a-z0-9_]{1,32}$'),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
comment on table app.profiles is 'One row per sign-in account. role and is_active change only through audited Super Admin RPCs.';
create index profiles_active_role_idx on app.profiles (role) where is_active;
create trigger trg_touch_updated_at before update on app.profiles
  for each row execute function app.touch_updated_at();
alter table app.profiles enable row level security;

-- Every new sign-in account gets an inactive Executive profile. Nothing from user_metadata is read.
create function app.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into app.profiles (id) values (new.id) on conflict (id) do nothing;
  return new;
end $$;
revoke all on function app.handle_new_user() from public, anon, authenticated;
create trigger trg_new_user_profile after insert on auth.users
  for each row execute function app.handle_new_user();

-- Accounts that already exist become inactive Executives too (fail closed).
insert into app.profiles (id) select id from auth.users on conflict (id) do nothing;
