-- Run after fixture.sql, net_stub.sql and 040 (twice). Prints PASS/FAIL lines and CHANGE_PING_RESULT <pass>/<fail>.
\set ON_ERROR_STOP 1
create temp table r (n serial, ok boolean, what text);
create or replace function pg_temp.chk(c boolean, w text) returns void language sql as $$ insert into r (ok, what) values (coalesce(c, false), w) $$;
create or replace function pg_temp.calls() returns bigint language sql as $$ select count(*) from net.calls $$;

-- off by default
update public.products set stock = stock - 1 where id = 1;
select pg_temp.chk(pg_temp.calls() = 0, 'switched off after install: a stock change sends nothing');
select pg_temp.chk((select not enabled and endpoint_url is null and secret is null from omnispace_api.change_ping_config), 'config starts empty and off');

-- settings are checked
do $$ begin
  begin update omnispace_api.change_ping_config set secret = 'short'; raise exception 'accepted';
  exception when check_violation then null; end;
end $$;
select pg_temp.chk(true, 'a secret shorter than 32 characters is refused');
do $$ begin
  begin update omnispace_api.change_ping_config set endpoint_url = 'http://example.com/api/sync-hook'; raise exception 'accepted';
  exception when check_violation then null; end;
end $$;
select pg_temp.chk(true, 'a plain http:// address is refused (https only)');

update omnispace_api.change_ping_config
   set endpoint_url = 'https://omnispace.example.com/api/sync-hook',
       secret = 'test-secret-0123456789-abcdefghijklmnop', enabled = true;

-- one statement, three rows: one ping
update public.products set stock = stock + 2 where id in (1, 2, 3);
select pg_temp.chk(pg_temp.calls() = 1, 'one statement changing 3 rows sends exactly one ping');
select pg_temp.chk((select url = 'https://omnispace.example.com/api/sync-hook' from net.calls order by n desc limit 1), 'ping goes to the configured address');
select pg_temp.chk((select body ? 'org' and body->>'org' = 'ZPU' and body ? 'sent_at' and (select count(*) from jsonb_object_keys(body)) = 2 from net.calls order by n desc limit 1),
                   'ping body holds only org ZPU and sent_at (no business data)');
select pg_temp.chk((select headers->>'x-omnispace-signature' ~ '^t=[0-9]{10},v1=[0-9a-f]{64}$' from net.calls order by n desc limit 1), 'signature header has t= and v1=');
select pg_temp.chk((select split_part(split_part(headers->>'x-omnispace-signature', ',', 2), '=', 2)
                         = encode(extensions.hmac(convert_to(split_part(split_part(headers->>'x-omnispace-signature', ',', 1), '=', 2) || '.' || body_text, 'UTF8'),
                                                  convert_to('test-secret-0123456789-abcdefghijklmnop', 'UTF8'), 'sha256'), 'hex')
                    from net.calls order by n desc limit 1), 'signature = HMAC-SHA256 of "<t>.<body as sent>" with the secret');
select pg_temp.chk((select abs(split_part(split_part(headers->>'x-omnispace-signature', ',', 1), '=', 2)::bigint - extract(epoch from now())) < 60 from net.calls order by n desc limit 1), 't is the current time');

-- throttle
update public.products set stock = stock - 1 where id = 4;
insert into public.orders values (1, 'Pending');
select pg_temp.chk(pg_temp.calls() = 1, 'changes within 30 seconds of the last ping send nothing more');
update omnispace_api.change_ping_state set last_ping_at = clock_timestamp() - interval '31 seconds';
delete from public.order_items where id = -1;   -- a statement that touches no rows still counts as activity
select pg_temp.chk(pg_temp.calls() = 2, 'after 30 seconds the next statement pings again');
select pg_temp.chk((select pings_sent = 2 from omnispace_api.change_ping_state), 'pings_sent counts the pings');

-- every watched table pings
do $$
declare t text; before bigint;
begin
  foreach t in array array['products', 'product_costs', 'orders', 'order_items', 'order_returns', 'expenses'] loop
    update omnispace_api.change_ping_state set last_ping_at = null;
    before := pg_temp.calls();
    execute format('delete from public.%I where id = -1', t);
    if pg_temp.calls() <> before + 1 then raise exception 'no ping from %', t; end if;
  end loop;
end $$;
select pg_temp.chk(true, 'each of the six watched tables pings');

-- rolled back change: nothing queued
update omnispace_api.change_ping_state set last_ping_at = null;
select pg_temp.calls() as before_rb \gset
begin;
update public.products set stock = 0 where id = 5;
rollback;
select pg_temp.chk(pg_temp.calls() = :before_rb, 'a rolled-back change leaves no ping queued');
select pg_temp.chk((select last_ping_at is null from omnispace_api.change_ping_state), 'a rolled-back change leaves the throttle untouched');

-- a failure never blocks ZPU's own write
insert into net.fail values (true);
update omnispace_api.change_ping_state set last_ping_at = null;
update public.products set stock = 7 where id = 5;
select pg_temp.chk((select stock = 7 from public.products where id = 5), 'with pg_net failing, ZPU''s update still succeeds');
delete from net.fail;
update omnispace_api.change_ping_config set enabled = false;
update omnispace_api.change_ping_state set last_ping_at = null;
select pg_temp.calls() as before_off \gset
update public.products set stock = 8 where id = 5;
select pg_temp.chk(pg_temp.calls() = :before_off, 'enabled = false pauses pings');
update omnispace_api.change_ping_config set enabled = true;

-- staff role: trigger runs as owner, staff cannot read the secret
set role authenticated;
update public.products set stock = 9 where id = 5;
reset role;
select pg_temp.chk((select stock = 9 from public.products where id = 5), 'a signed-in staff role can still change stock');
select pg_temp.chk(pg_temp.calls() = :before_off + 1, 'a staff change pings (trigger runs with its owner''s rights)');
set role authenticated;
do $$ begin
  begin perform 1 from omnispace_api.change_ping_config; raise exception 'readable';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
select pg_temp.chk(true, 'authenticated cannot read the config (secret)');
set role anon;
do $$ begin
  begin perform 1 from omnispace_api.change_ping_config; raise exception 'readable';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
select pg_temp.chk(true, 'anon cannot read the config (secret)');
select pg_temp.chk((select relrowsecurity from pg_class where oid = 'omnispace_api.change_ping_config'::regclass), 'RLS is on for the config table');
select pg_temp.chk((select count(*) = 6 from pg_trigger where tgname = 'omnispace_change_ping' and not tgisinternal), 'exactly six triggers (re-running 040 made no duplicates)');

select case when ok then 'PASS  ' else 'FAIL  ' end || what from r order by n;
select 'CHANGE_PING_RESULT ' || count(*) filter (where ok) || '/' || count(*) filter (where not ok) from r;
