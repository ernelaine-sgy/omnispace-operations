-- Read-only. Run in Supabase > SQL Editor. It changes nothing.
-- Gives one column of SQL: every function, trigger, security rule, view, index and
-- foreign key in the public schema (plus the triggers on auth.users).
-- Then use "Copy" or "Download CSV" on the results, or send them to Claude to assemble the full files.
select sql from (
  select 1 as o, proname::text as n, pg_get_functiondef(oid) || ';' as sql
    from pg_proc where pronamespace = 'public'::regnamespace
  union all
  select 2, tgname::text, pg_get_triggerdef(oid) || ';'
    from pg_trigger
   where not tgisinternal
     and (tgrelid in (select oid from pg_class where relnamespace = 'public'::regnamespace)
          or tgrelid = 'auth.users'::regclass)
  union all
  select 3, tablename || '.' || policyname,
         format('create policy %I on public.%I for %s to %s%s%s;',
                policyname, tablename, cmd, array_to_string(roles, ','),
                case when qual is not null then ' using (' || qual || ')' else '' end,
                case when with_check is not null then ' with check (' || with_check || ')' else '' end)
    from pg_policies where schemaname = 'public'
  union all
  select 4, viewname::text, 'create or replace view public.' || viewname || ' as ' || definition
    from pg_views where schemaname = 'public'
  union all
  select 5, indexname::text, indexdef || ';'
    from pg_indexes i
   where schemaname = 'public'
     and not exists (select 1 from pg_constraint c where c.conname = i.indexname and c.connamespace = 'public'::regnamespace)
  union all
  select 6, conname::text,
         'alter table ' || conrelid::regclass || ' add constraint ' || conname || ' ' || pg_get_constraintdef(oid) || ';'
    from pg_constraint where connamespace = 'public'::regnamespace and contype = 'f'
) x
order by o, n;
