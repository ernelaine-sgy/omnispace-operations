-- Fingerprint of everything OmniSpace defines (objects, privileges, policies, settings), one md5 per category.
-- Used to prove that rolling back a milestone returns the database to exactly the state before it.
-- Read-only. Audit rows are excluded on purpose (append-only: a rollback adds an event, it never removes one).
\pset format unaligned
\pset tuples_only on
with s(n) as (values ('app'),('org'),('integration'),('core'),('reporting'),('audit'),('api'),('governance'))
select 'functions|'   || md5(coalesce(string_agg(p.oid::regprocedure::text || pg_get_functiondef(p.oid) || coalesce(p.proacl::text,''), '' order by p.oid::regprocedure::text), ''))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace join s on s.n = n.nspname
union all
select 'relations|'   || md5(coalesce(string_agg(n.nspname || '.' || c.relname || c.relkind::text || c.relrowsecurity::text || coalesce(c.relacl::text,''), '' order by n.nspname, c.relname), ''))
  from pg_class c join pg_namespace n on n.oid = c.relnamespace join s on s.n = n.nspname where c.relkind in ('r','v','m','S','i','p')
union all
select 'columns|'     || md5(coalesce(string_agg(table_schema || '.' || table_name || '.' || column_name || data_type || is_nullable || coalesce(column_default,'') || coalesce(generation_expression,''), '' order by table_schema, table_name, ordinal_position), ''))
  from information_schema.columns where table_schema in (select n from s)
union all
select 'constraints|' || md5(coalesce(string_agg(conrelid::regclass::text || conname || pg_get_constraintdef(c.oid), '' order by conrelid::regclass::text, conname), ''))
  from pg_constraint c join pg_namespace n on n.oid = c.connamespace join s on s.n = n.nspname
union all
select 'indexes|'     || md5(coalesce(string_agg(indexdef, '' order by schemaname, indexname), '')) from pg_indexes where schemaname in (select n from s)
union all
select 'policies|'    || md5(coalesce(string_agg(schemaname || tablename || policyname || cmd || roles::text || coalesce(qual,'') || coalesce(with_check,''), '' order by schemaname, tablename, policyname), ''))
  from pg_policies where schemaname in (select n from s)
union all
select 'triggers|'    || md5(coalesce(string_agg(t.tgrelid::regclass::text || t.tgname || pg_get_triggerdef(t.oid), '' order by t.tgrelid::regclass::text, t.tgname), ''))
  from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace join s on s.n = n.nspname where not t.tgisinternal
union all
select 'views|'       || md5(coalesce(string_agg(schemaname || viewname || definition, '' order by schemaname, viewname), '')) from pg_views where schemaname in (select n from s)
union all
select 'schemas|'     || md5(coalesce(string_agg(nspname || coalesce(nspacl::text,''), '' order by nspname), '')) from pg_namespace where nspname in (select n from s)
union all
select 'settings|'    || md5(coalesce(string_agg(setting_key || setting_value::text, '' order by setting_key), '')) from app.system_settings
union all
select 'org_rows|'    || md5(coalesce(string_agg(row(org_key, org_code, org_name, is_active)::text, '' order by org_key), '')) from org.organization;
