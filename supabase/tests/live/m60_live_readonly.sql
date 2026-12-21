-- Read-only check of migration 60 on a live database (hand-written, not generated). Changes nothing.
-- Expect: LIVE_M60_READONLY passed=9 failed=0
with c(ok, msg) as (values
  (to_regprocedure('api.top_customers_v1(date,date,text[],integer)') is not null, 'api.top_customers_v1 exists'),
  (has_function_privilege('authenticated', 'api.top_customers_v1(date,date,text[],integer)', 'EXECUTE'), 'signed-in users may call it (it checks the role itself)'),
  (not has_function_privilege('anon', 'api.top_customers_v1(date,date,text[],integer)', 'EXECUTE'), 'anonymous callers may not'),
  (not has_function_privilege('authenticated', 'reporting._customer_pseudonym(smallint,text,text)', 'EXECUTE'), 'nobody signed in can compute a pseudonym'),
  (not has_schema_privilege('authenticated', 'privacy', 'USAGE') and not has_schema_privilege('anon', 'privacy', 'USAGE'), 'the key''s schema is closed to API roles'),
  ((select count(*) = 1 from privacy.customer_pseudonym_secret where length(secret) >= 32), 'one pseudonym key exists'),
  ((select prosecdef from pg_proc where oid = 'api.top_customers_v1(date,date,text[],integer)'::regprocedure), 'the function runs with its owner''s rights (it alone reads the key)'),
  ((select count(*) = 1 from reporting.metric_definition where metric_code = 'customer_net_sales'), 'the spending definition is in the metric dictionary'),
  ((select count(*) >= 1 from audit.audit_log where action = 'migration.top_customers_privacy'), 'the migration is in the audit log'))
select format('LIVE_M60_READONLY passed=%s failed=%s failures=%s', count(*) filter (where ok), count(*) filter (where not ok),
              coalesce(string_agg(msg, ' | ') filter (where not ok), 'none')) from c;
