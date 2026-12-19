-- Rollback of migration 35: removes the store push receiver, its tables, the change-channel policy and run type 'push'.
-- Push batches already recorded stay (sync batches are append-only); their run type stays allowed while any exist.
begin;

do $$ begin
  if to_regprocedure('api.receive_store_push(text,text)') is null then
    raise exception 'M35 is not installed here; nothing to roll back.';
  end if;
end $$;

do $$ begin
  if to_regclass('realtime.messages') is not null then
    execute 'drop policy if exists omnispace_data_listen on realtime.messages';
  end if;
end $$;
drop function api.receive_store_push(text, text);
revoke usage on schema api from anon;
drop function integration.receive_store_push(text, text);
drop function integration._store_push_entity(smallint, smallint, text, jsonb);
drop function integration._store_push_hmac(text, text);
drop table integration.store_push_inbox;
drop table integration.store_push_seen;
drop table integration.store_push;
do $$ begin
  if not exists (select 1 from integration.sync_batch where run_type = 'push') then
    alter table integration.sync_batch drop constraint sync_batch_run_type_check;
    alter table integration.sync_batch add constraint sync_batch_run_type_check
      check (run_type in ('backfill','incremental','manual','retry','replay'));
  end if;
end $$;

select audit.write_event('migration.rollback_m35_store_realtime_push', 'integration.store_push', null, null, 'success',
  '{"rolled_back":["20261212000035"]}'::jsonb, 'system');
commit;
