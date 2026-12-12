-- Milestone 1 / migration 7: safety net. Fails the migration if any table in an owned schema lacks RLS.
-- Policies arrive in Milestone 2; until then nothing is readable by anon/authenticated.
do $$
declare r record; gaps text := '';
begin
  for r in select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where c.relkind in ('r','p') and n.nspname in ('app','org','integration','core','reporting','audit')
             and not c.relrowsecurity
  loop gaps := gaps || format(' %I.%I', r.nspname, r.relname); end loop;
  if gaps <> '' then raise exception 'RLS not enabled on:%', gaps; end if;
end $$;
