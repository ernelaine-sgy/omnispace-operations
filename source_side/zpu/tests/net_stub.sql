create schema if not exists net;
create table if not exists net.calls (n bigserial primary key, url text, body jsonb, headers jsonb, body_text text);
create table if not exists net.fail (on_ boolean not null);
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
  headers jsonb default '{"Content-Type":"application/json"}', timeout_milliseconds integer default 5000)
returns bigint language plpgsql as $$
declare v bigint;
begin
  if exists (select 1 from net.fail where on_) then raise exception 'stand-in pg_net is down'; end if;
  insert into net.calls (url, body, headers, body_text) values (url, body, headers, body::text) returning n into v;
  return v;
end $$;
