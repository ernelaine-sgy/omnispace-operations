-- ROLLBACK for Milestone 7 (migration 30: api.admin_connection_overview). Returns the database to its post-M6
-- definition (scripts/test_rollback.sh m7). No data is involved. The Data Integration screen needs this function.
begin;
do $$ begin
  if to_regprocedure('api.admin_connection_overview()') is null then
    raise exception 'M7 is not installed here; nothing to roll back.';
  end if;
end $$;
drop function api.admin_connection_overview();
select audit.write_event('migration.rollback_m7_data_integration', 'api', null, null, 'success', '{"rolled_back":["20261212000030"]}'::jsonb, 'system');
commit;
