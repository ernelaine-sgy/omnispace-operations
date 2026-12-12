-- Generates docs/data-dictionary/current.md from a clean install:  psql -d omnispace_central_test -qAt -f scripts/gen_data_dictionary.sql
\pset format unaligned
\pset tuples_only on
select '# Data dictionary (generated from the tested clean install; do not edit by hand)' || E'\n';
select E'## ' || c.table_schema || '.' || c.table_name ||
       coalesce(E'\n\n' || obj_description(format('%I.%I', c.table_schema, c.table_name)::regclass, 'pg_class'), '') ||
       E'\n\n| Column | Type | Null | Default |\n|---|---|---|---|\n' ||
       string_agg('| ' || c.column_name || ' | ' || c.data_type || ' | ' || c.is_nullable || ' | ' || coalesce(replace(c.column_default, '|', '/'), '') || ' |', E'\n' order by c.ordinal_position) || E'\n'
from information_schema.columns c join information_schema.tables t using (table_schema, table_name)
where c.table_schema in ('app','org','audit','integration','core','reporting') and t.table_type = 'BASE TABLE'
group by c.table_schema, c.table_name order by c.table_schema, c.table_name;
select E'## Row-level security policies\n\n| Table | Policy | Command | Role | Rule |\n|---|---|---|---|---|';
select '| ' || schemaname || '.' || tablename || ' | ' || policyname || ' | ' || cmd || ' | ' || array_to_string(roles, ',') || ' | ' || coalesce(qual, '') || ' |'
from pg_policies where schemaname in ('app','org','audit','integration') order by schemaname, tablename, policyname;
select E'\n## API surface (schema api, the only schema meant for the Data API)\n\n| Object | Kind | Signature |\n|---|---|---|';
select '| api.' || c.relname || ' | view (security_invoker) | |' from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='api' and c.relkind='v' order by c.relname;
select '| api.' || p.proname || ' | function | (' || pg_get_function_arguments(p.oid) || ') returns ' || pg_get_function_result(p.oid) || ' |'
from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='api' order by p.proname;
select E'\n## Worker-only functions (role omnispace_worker; NOLOGIN until D3)\n\n| Function | Signature |\n|---|---|';
select '| ' || n.nspname || '.' || p.proname || ' | (' || pg_get_function_arguments(p.oid) || ') returns ' || pg_get_function_result(p.oid) || ' |'
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('integration','audit') and has_function_privilege('omnispace_worker', p.oid, 'EXECUTE') order by 1;
