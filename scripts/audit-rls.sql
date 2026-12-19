-- Fails (raises) when any table in an OmniSpace schema has RLS disabled. Safe to run on any environment.
do $$
declare r record; gaps text := '';
begin
  for r in select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where c.relkind in ('r','p') and n.nspname in ('public','app','org','integration','core','reporting','audit','decision')
             and not c.relrowsecurity
  loop gaps := gaps || format(' %I.%I', r.nspname, r.relname); end loop;
  if gaps <> '' then raise exception 'RLS AUDIT FAILED, no RLS on:%', gaps; end if;
  raise notice 'PASS  RLS audit: every table in owned schemas has RLS enabled';
end $$;
