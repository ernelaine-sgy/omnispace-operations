-- ROLLBACK for Milestone 6 (migration 29: sync runner support). Returns the database to its exact post-M5 definition
-- (proved by scripts/test_rollback.sh m6). Unschedule the runner first (see supabase/deploy/schedule_sync_runner.sql)
-- and delete the Edge Function, or it will fail on every start.
-- Effect on data: drops the watermark table and the connection columns publishable_key, sync_email,
-- sync_requested_at, last_error_code. Vault secrets created by api.admin_configure_connection are NOT deleted here
-- (delete them in the Vault screen if wanted). Batches, logs, checkpoints, facts and audit rows are untouched.
begin;

do $$ begin
  if to_regprocedure('integration.finish_run(smallint,boolean,text,boolean)') is null then
    raise exception 'M6 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function if exists api.admin_configure_connection(text, text, text, text, text);
drop function if exists api.admin_set_connection_enabled(text, boolean);
drop function if exists api.admin_request_sync(text);
drop function if exists integration.due_connections(timestamptz);
drop function if exists integration.connection_credentials(smallint);
drop function if exists integration.record_capability(smallint, jsonb);
drop function if exists integration.next_window(smallint, text);
drop function if exists integration.open_batch(smallint, smallint, text, text, timestamptz, text, timestamptz);
drop function if exists integration.record_cursor(uuid, timestamptz, text);
drop function if exists integration.finish_batch(uuid, text, boolean);
drop function if exists integration.finish_run(smallint, boolean, text, boolean);
drop function if exists integration.mark_stale(timestamptz);
drop table if exists integration.sync_watermark;
-- connections go back to "configured by nobody": disable first so the M1 enable-requires-config rule still holds
update org.org_connection set is_enabled = false, status = 'paused' where is_enabled;
alter table org.org_connection
  drop constraint if exists org_connection_data_api_config,
  drop column if exists publishable_key, drop column if exists sync_email,
  drop column if exists sync_requested_at, drop column if exists last_error_code;
revoke omnispace_worker from postgres;

select audit.write_event('migration.rollback_m6_sync_runner', 'integration', null, null, 'success',
  '{"rolled_back":["20261212000029"],"data":"watermarks and connection settings dropped; Vault secrets kept"}'::jsonb, 'system');
commit;
