-- Phase 7 regression & verification suite for Phases 2 through 6. Forecasting & Risks (Phase 5 forecasts, the risk
-- register) was removed by migration 63 and is no longer listed.
-- Safe to run read-only checks or inside a rolled-back transaction.

-- 1. Verify all Phase 2-6 schemas & tables exist with RLS enabled
select
  n.nspname || '.' || c.relname as table_name,
  c.relrowsecurity as rls_enabled
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r'
  and (
    n.nspname in ('collab', 'governance')
    or (n.nspname = 'reporting' and c.relname in ('saved_olap_query'))
  )
order by 1;

-- 2. Verify all Phase 2-6 API views exist
select table_name
from information_schema.views
where table_schema = 'api'
  and table_name in (
    'v_collab_threads', 'v_collab_messages', 'v_shared_documents', 'v_data_requests',
    'v_dq_issues', 'v_control_checks', 'v_compliance_summary',
    'v_saved_olap_queries', 'v_olap_returns_by_org_month',
    'v_quarantine_masked'
  )
order by 1;

-- 3. Verify sensitive-field masking function
select
  integration.mask_sensitive_json('{"email":"a@b.com","phone":"0917","customer_name":"Jane","order_id":"ORD-1"}'::jsonb) as masked_sample;
