-- LIVE variant (generated from m3_sync.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 3 acceptance tests: source-system registry, sync batches, checkpoints, logs, quarantine, and who may see
-- or change them. Runs in one transaction that is ALWAYS rolled back (no batches, logs, quarantine rows, users or audit
-- rows remain). Results are collected and a failure raises at the end.
-- The owner must be able to SET ROLE to the worker to test its privileges (granted only inside this transaction).
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, p_aal text, stmt text, p_role text default 'authenticated') returns text
language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', p_aal, 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;
-- Shorthands
create function pg_temp.w(stmt text) returns text language sql as $$ select pg_temp.run_as(null, '', stmt, 'omnispace_worker') $$;
create function pg_temp.owner(stmt text) returns text language plpgsql as $$
declare v text; begin begin execute stmt into v; exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm; end; return coalesce(v,'<null>'); end $$;

create temp table k (name text primary key, val text);
insert into k values ('admin','bbbbbbbb-0000-0000-0000-000000000001'), ('exec','bbbbbbbb-0000-0000-0000-000000000002'),
                     ('pending','bbbbbbbb-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
-- a throwaway pending organization for the pending guard (ZPU itself was approved by migration 33)
insert into org.organization (org_code, org_name, is_active, registry_status) values ('TESTPEND', 'Test pending', false, 'pending');
insert into k select 'zpu',  org_key::text from org.organization where org_code = 'TESTPEND';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;

insert into auth.users (id, email) select val::uuid, name || '@m3.test' from k where name in ('admin','exec','pending');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true where id = pg_temp.uid('exec');

-- Batch insert helper text (worker). %s placeholders: org, source, entity, run_type, since, until, idem, retry_of
create function pg_temp.batch_sql(org text, src text, ent text, rt text, since text, until text, idem text, retry text default 'null')
returns text language sql as $$
  select format($f$insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until, idempotency_key, retry_of)
                  values (%s, %s, %L, %L, %L, %L, %L, %s) on conflict (idempotency_key) do nothing returning batch_id::text$f$,
                org, src, ent, rt, since, until, idem, retry) $$;

-- ============ 1. Source-system registry ============
select pg_temp.chk((select array_agg(system_code || ':' || approval_status || ':' || is_active::text order by system_code)
                    = array['KPOP_HAVEN:approved:false','PSG_PROGEAR:provisional:false','ZPU_COMPUTERS:provisional:false'] from org.source_system),
                   'source systems: KPOP_HAVEN (approved), PSG_PROGEAR and ZPU_COMPUTERS (provisional), all inactive');
select pg_temp.chk((select bool_and(contract_version = '1.3' and adapter_ref like 'baseline/approved_baseline/%') from org.source_system where system_code <> 'ZPU_COMPUTERS')
                   and (select contract_version = '1.3' and adapter_ref like 'loader/%' from org.source_system where system_code = 'ZPU_COMPUTERS'),
                   'KPOP and PSG point at their approved baseline adapters and ZPU at the warehouse loader, all contract 1.3');
select pg_temp.chk(pg_temp.owner(format($$insert into org.source_system (org_key, system_code, system_name, approval_status) values (%s, 'ZPU_SRC', 'x', 'pending') returning 1$$, pg_temp.k('zpu'))) like '%ORG_PENDING%',
                   'a source system cannot be registered for a pending organization');
select pg_temp.chk(pg_temp.owner($$update org.source_system set is_active = true, contract_version = null where system_code = 'PSG_PROGEAR' returning 1$$) like '%source_system_active_needs_contract%',
                   'a source system cannot be active without a contract version');

select pg_temp.chk(pg_temp.w('select count(*) from org.organization') = '4' and pg_temp.w('select count(*) from org.source_system') = '3',
                   'the worker can see the organizations and source systems it was granted (RLS policy for the worker)');
select pg_temp.chk(pg_temp.w(format($$insert into org.org_capability(org_key,contract_version,timezone,currency_code,order_time_precision,tax_basis,supports)
                   values (%s,'1.3','Asia/Manila','PHP','date','exclusive','{"returns":true,"expenses":true,"targets":true,"inventory_history":true,"channel":true}') returning 1$$, pg_temp.k('zpu'))) like '%ORG_PENDING%',
                   'the worker cannot record capabilities for a pending organization');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from app.profiles where false') = '0'
               and pg_temp.w('select count(*) from app.profiles') like 'ERR:42501:%', 'the worker cannot read user profiles');

-- ============ 2. Batches (as the worker role) ============
insert into k values ('b1', pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'backfill',
                                     '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0001')));
select pg_temp.chk(pg_temp.k('b1') ~ '^[0-9a-f-]{36}$', 'worker creates a queued batch');
select pg_temp.chk((select status = 'queued' from integration.sync_batch where batch_id = pg_temp.k('b1')::uuid), 'new batch is queued');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'backfill',
                   '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0001')) = '<null>',
                   'repeating a batch request with the same idempotency key creates nothing new (call)');
select pg_temp.chk((select count(*) = 1 from integration.sync_batch where idempotency_key = 'test-batch-0001'),
                   'repeating a batch request with the same idempotency key creates nothing new (resulting state)');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'incremental',
                   '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0002')) like '%sync_batch_one_active_idx%',
                   'a second active batch for the same source and entity is rejected');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('kpop'), pg_temp.k('psg_src'), 'products', 'backfill',
                   '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0003')) like '%SOURCE_ORG_MISMATCH%',
                   'a batch whose source system belongs to another organization is rejected');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'customers', 'backfill',
                   '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0004')) like '%sync_batch_entity_check%',
                   'an entity outside the contract v1.3 list is rejected');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'products', 'backfill',
                   '2026-12-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0005')) like '%sync_batch_window%',
                   'updated_until must be after updated_since');
select pg_temp.chk(pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'products', 'retry',
                   '2026-01-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0006')) like '%sync_batch_retry_link%',
                   'a retry batch must name the batch it retries');
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_batch (org_key, source_system_key, entity, run_type, status, started_at, updated_since, updated_until)
                   values (%s, %s, 'products', 'manual', 'running', now(), '2026-01-01', '2026-02-01') returning 1$$, pg_temp.k('psg'), pg_temp.k('psg_src'))) like '%BATCH_MUST_START_QUEUED%',
                   'a batch cannot be inserted already running');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set status = 'succeeded', started_at = now(), finished_at = now() where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%BATCH_BAD_TRANSITION%',
                   'queued cannot jump straight to succeeded');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set updated_until = '2026-12-02' where batch_id = %L returning 1$$, pg_temp.k('b1'))) like 'ERR:42501:%',
                   'worker cannot change a batch''s request window (no column privilege)');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set status = 'running', started_at = now() where batch_id = %L returning status$$, pg_temp.k('b1'))) = 'running',
                   'worker moves the batch to running');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set status = 'succeeded', finished_at = now(), records_received = 3, records_accepted = 2, records_rejected = 1 where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%sync_batch_outcome%',
                   'a batch with rejected records cannot be marked succeeded');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set records_received = 2, records_accepted = 3 where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%sync_batch_counts%',
                   'accepted + rejected cannot exceed received');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set cursor_end_updated_at = '2026-12-05T00:00:00Z', cursor_end_key = 'x' where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%sync_batch_cursor_bounds%',
                   'the end cursor cannot pass the fixed updated_until boundary');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set cursor_end_updated_at = '2026-11-01T00:00:00Z' where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%sync_batch_cursor_pair%',
                   'cursor timestamp and key must be set together');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set status = 'succeeded', finished_at = now(), records_received = 2, records_accepted = 2,
                   records_processed = 2, cursor_end_updated_at = '2026-11-01T00:00:00Z', cursor_end_key = 'a' where batch_id = %L returning status$$, pg_temp.k('b1'))) = 'succeeded',
                   'worker finishes the batch as succeeded with counts and end cursor');
select pg_temp.chk(pg_temp.w(format($$update integration.sync_batch set records_processed = 1 where batch_id = %L returning 1$$, pg_temp.k('b1'))) like '%BATCH_IMMUTABLE%',
                   'a finished batch cannot be changed');
select pg_temp.chk(pg_temp.w(format($$delete from integration.sync_batch where batch_id = %L returning 1$$, pg_temp.k('b1'))) like 'ERR:42501:%',
                   'worker cannot delete batches');
select pg_temp.chk(pg_temp.owner('delete from integration.sync_batch where false') like '%append-only%',
                   'batches cannot be deleted even by the owner (trigger)');

-- ============ 3. Checkpoints ============
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_checkpoint (source_system_key, entity, org_key, cursor_updated_at, cursor_key, last_batch_id, last_success_at)
                   values (%s, 'order_lines', %s, now(), 'z', %L, now()) returning 1$$, pg_temp.k('psg_src'), pg_temp.k('psg'), pg_temp.k('b1'))) like 'ERR:42501:%',
                   'worker cannot write a checkpoint directly');
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b1'))) = 'advanced', 'advance_checkpoint records the first cursor');
select pg_temp.chk((select cursor_updated_at = '2026-11-01T00:00:00Z' and cursor_key = 'a' and last_batch_id = pg_temp.k('b1')::uuid
                      from integration.sync_checkpoint where source_system_key = pg_temp.k('psg_src')::smallint and entity = 'order_lines'),
                   'checkpoint holds the batch''s composite cursor (updated_at, key)');
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b1'))) = 'unchanged', 'advancing again with the same batch is a no-op');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select integration.advance_checkpoint(%L)', pg_temp.k('b1'))) like 'ERR:42501:%',
                   'signed-in users (even Super Admin) cannot call advance_checkpoint');

-- b2: same timestamp, key 'B'. Byte order puts 'B' before 'a', so this must be refused as a regression.
insert into k values ('b2', pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'incremental',
                                     '2026-10-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0007')));
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b2'))) like '%BATCH_NOT_SUCCESSFUL%',
                   'a queued batch cannot advance the checkpoint');
select pg_temp.w(format($$update integration.sync_batch set status = 'running', started_at = now() where batch_id = %L returning 1$$, pg_temp.k('b2')));
select pg_temp.w(format($$update integration.sync_batch set status = 'succeeded', finished_at = now(), records_received = 1, records_accepted = 1,
                 cursor_end_updated_at = '2026-11-01T00:00:00Z', cursor_end_key = 'B' where batch_id = %L returning 1$$, pg_temp.k('b2')));
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b2'))) like '%CURSOR_REGRESSION%',
                   'a cursor behind the checkpoint is refused, using byte-wise key order like the adapters');

-- b3: later cursor advances; b4: an empty run only refreshes freshness.
insert into k values ('b3', pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'incremental',
                                     '2026-10-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0008')));
select pg_temp.w(format($$update integration.sync_batch set status = 'running', started_at = now() where batch_id = %L returning 1$$, pg_temp.k('b3')));
select pg_temp.w(format($$update integration.sync_batch set status = 'partial', finished_at = now(), records_received = 2, records_accepted = 1, records_rejected = 1,
                 cursor_end_updated_at = '2026-11-15T00:00:00Z', cursor_end_key = 'L-9' where batch_id = %L returning 1$$, pg_temp.k('b3')));
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b3'))) = 'advanced', 'a partial batch (rejects quarantined) advances the checkpoint');
insert into k values ('b4', pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'incremental',
                                     '2026-11-15T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0009')));
select pg_temp.w(format($$update integration.sync_batch set status = 'running', started_at = now() where batch_id = %L returning 1$$, pg_temp.k('b4')));
select pg_temp.w(format($$update integration.sync_batch set status = 'succeeded', finished_at = clock_timestamp() where batch_id = %L returning 1$$, pg_temp.k('b4')));
select pg_temp.chk(pg_temp.w(format('select integration.advance_checkpoint(%L)', pg_temp.k('b4'))) = 'refreshed',
                   'an empty run keeps the cursor and refreshes freshness (call)');
select pg_temp.chk((select cursor_key = 'L-9' and last_batch_id = pg_temp.k('b4')::uuid from integration.sync_checkpoint
                     where source_system_key = pg_temp.k('psg_src')::smallint and entity = 'order_lines'),
                   'an empty run keeps the cursor and refreshes freshness (resulting state)');

-- ============ 4. Sync log ============
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_log (batch_id, org_key, level, event, message, details)
                   values (%L, %s, 'error', 'page.validation_failed', 'one record failed contract validation', '{"page":1}') returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) = '1',
                   'worker writes a log line for a batch');
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_log (batch_id, org_key, level, event, details)
                   values (%L, %s, 'info', 'page.fetched', '{"token":"abc"}') returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) like '%sync_log_no_secret_keys%',
                   'a log line carrying a secret-looking key is rejected');
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_log (batch_id, org_key, level, event) values (%L, %s, 'info', 'page.fetched') returning 1$$, pg_temp.k('b3'), pg_temp.k('kpop'))) like '%LOG_ORG_MISMATCH%',
                   'a log line must name its batch''s organization');
select pg_temp.chk(pg_temp.w(format($$insert into integration.sync_log (org_key, level, event) values (%s, 'info', 'Bad Event') returning 1$$, pg_temp.k('psg'))) like '%sync_log_event_check%',
                   'log event codes must be lower-case dotted identifiers');
select pg_temp.chk(pg_temp.owner('update integration.sync_log set message = message where false') like '%append-only%', 'the sync log is append-only');

-- ============ 5. Quarantine ============
insert into k values ('q1', pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, source_record_key, payload, reasons)
   values (%L, %s, 'order_lines', 'L-7', '{"source_order_line_id":"L-7","line_total":"abc"}', '["line_total is not a decimal string"]')
   on conflict do nothing returning quarantine_id::text$$, pg_temp.k('b3'), pg_temp.k('psg'))));
select pg_temp.chk(pg_temp.k('q1') ~ '^\d+$', 'worker quarantines a rejected record with its payload and reasons');
select pg_temp.chk(pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, source_record_key, payload, reasons)
   values (%L, %s, 'order_lines', 'L-7', '{}', '["dup"]') on conflict do nothing returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) = '<null>',
                   'the same record is quarantined only once per batch (call)');
select pg_temp.chk((select count(*) = 1 from integration.quarantine_record where batch_id = pg_temp.k('b3')::uuid and source_record_key = 'L-7'),
                   'the same record is quarantined only once per batch (resulting state)');
select pg_temp.chk(pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, payload, reasons)
   values (%L, %s, 'products', '{}', '["x"]') returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) like '%QUARANTINE_BATCH_MISMATCH%',
                   'quarantine entity must match its batch');
select pg_temp.chk(pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, payload, reasons)
   values (%L, %s, 'order_lines', '{}', '[]') returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) like '%quarantine_record_reasons_check%',
                   'a quarantined record must carry at least one reason');
select pg_temp.chk(pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, payload, reasons, status)
   values (%L, %s, 'order_lines', '{}', '["x"]', 'discarded') returning 1$$, pg_temp.k('b3'), pg_temp.k('psg'))) like '%QUARANTINE_MUST_START_OPEN%',
                   'a quarantined record must start open');
select pg_temp.chk(pg_temp.w(format($$update integration.quarantine_record set reviewed_by = %L where quarantine_id = %s returning 1$$, pg_temp.uid('admin'), pg_temp.k('q1'))) like 'ERR:42501:%',
                   'worker cannot make review decisions');
select pg_temp.chk(pg_temp.owner(format($$update integration.quarantine_record set payload = '{}' where quarantine_id = %s returning 1$$, pg_temp.k('q1'))) like '%QUARANTINE_EVIDENCE_IMMUTABLE%',
                   'the stored record and reasons can never be edited');
select pg_temp.chk(pg_temp.owner('delete from integration.quarantine_record where false') like '%append-only%', 'quarantined records cannot be deleted');

-- ============ 6. Who sees what ============
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_source_systems') = '3', 'Executive sees the source-system registry (three source systems)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_sync_batches')::int >= 4, 'Executive sees batch status');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_sync_checkpoints') = '1', 'Executive sees checkpoint freshness');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_sync_log') = '0', 'Executive sees no operational log lines');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_quarantine') = '0', 'Executive sees no quarantined records');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from integration.quarantine_record') = '0', 'Executive sees no quarantine rows even querying the table directly');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1',
                   'select (select count(*) from api.v_source_systems) + (select count(*) from api.v_sync_batches) + (select count(*) from api.v_sync_checkpoints)') = '0',
                   'an inactive user sees no synchronization data');
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*) from api.v_sync_batches', 'anon') like 'ERR:42501:%', 'anon cannot read synchronization views');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*) from api.v_sync_log')::int >= 1, 'Super Admin sees the operational log');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*) from api.v_quarantine')::int >= 1, 'Super Admin sees quarantined records');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format($$insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
                   values (%s, %s, 'products', 'manual', '2026-01-01', '2026-02-01') returning 1$$, pg_temp.k('psg'), pg_temp.k('psg_src'))) like 'ERR:42501:%',
                   'signed-in users cannot create batches directly');

-- ============ 7. Quarantine review (Super Admin RPC) ============
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format($$select api.admin_review_quarantine(%s, 'request_replay')::text$$, pg_temp.k('q1'))) like 'ERR:PT403:FORBIDDEN', 'Executive cannot review quarantine');
-- Migration 47 removed the MFA requirement: without MFA the call passes the gate and reaches the review checks.
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format($$select api.admin_review_quarantine(%s, 'discard')::text$$, pg_temp.k('q1'))) like 'ERR:PT400:NOTE_REQUIRED', 'Super Admin without MFA reaches the review checks (migration 47)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'discard')::text$$, pg_temp.k('q1'))) like 'ERR:PT400:NOTE_REQUIRED', 'discarding requires a note');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'delete')::text$$, pg_temp.k('q1'))) like 'ERR:PT400:INVALID_ACTION', 'unknown review action is rejected');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select api.admin_review_quarantine(999999999, ''request_replay'')::text') like 'ERR:PT404:QUARANTINE_NOT_FOUND', 'unknown quarantine id is rejected');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'request_replay')::text$$, pg_temp.k('q1'))) = 'true',
                   'Super Admin with MFA requests a replay; reviewer is recorded (call)');
select pg_temp.chk((select status = 'replay_requested' and reviewed_by = pg_temp.uid('admin') from integration.quarantine_record where quarantine_id = pg_temp.k('q1')::bigint),
                   'Super Admin with MFA requests a replay; reviewer is recorded (resulting state)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'request_replay')::text$$, pg_temp.k('q1'))) = 'false',
                   'repeating the same review action is a no-op and writes no second audit event (call)');
select pg_temp.chk((select count(*) = 1 from audit.audit_log where action = 'quarantine.request_replay' and entity_id = pg_temp.k('q1')),
                   'repeating the same review action is a no-op and writes no second audit event (resulting state)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'cancel_replay')::text$$, pg_temp.k('q1'))) = 'true',
                   'a replay request can be cancelled back to open (call)');
select pg_temp.chk((select status = 'open' and reviewed_by is null from integration.quarantine_record where quarantine_id = pg_temp.k('q1')::bigint),
                   'a replay request can be cancelled back to open (resulting state)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'resolve', 'fixed at source; next sync carries it')::text$$, pg_temp.k('q1'))) = 'true',
                   'resolving is audited with old and new status and the acting admin (call)');
select pg_temp.chk((select details = '{"old":"open","new":"resolved"}'::jsonb and actor_id = pg_temp.uid('admin')
                      from audit.audit_log where action = 'quarantine.resolve' and entity_id = pg_temp.k('q1')),
                   'resolving is audited with old and new status and the acting admin (resulting state)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'discard', 'changed my mind')::text$$, pg_temp.k('q1'))) like 'ERR:PT409:INVALID_TRANSITION',
                   'a resolved record cannot be re-decided');

-- Replay path: a second record, replay requested, then the worker marks it replayed only via a real replay batch.
insert into k values ('q2', pg_temp.w(format($$insert into integration.quarantine_record (batch_id, org_key, entity, source_record_key, payload, reasons)
   values (%L, %s, 'order_lines', 'L-8', '{"source_order_line_id":"L-8"}', '["unknown status"]') returning quarantine_id::text$$, pg_temp.k('b3'), pg_temp.k('psg'))));
select pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($$select api.admin_review_quarantine(%s, 'request_replay')::text$$, pg_temp.k('q2')));
select pg_temp.chk(pg_temp.w(format($$update integration.quarantine_record set status = 'replayed', replayed_in_batch = %L where quarantine_id = %s returning 1$$, pg_temp.k('b3'), pg_temp.k('q2'))) like '%QUARANTINE_REPLAY_BATCH_INVALID%',
                   'a record can only be marked replayed by a replay batch');
insert into k values ('b5', pg_temp.w(pg_temp.batch_sql(pg_temp.k('psg'), pg_temp.k('psg_src'), 'order_lines', 'replay',
                                     '2026-10-01T00:00:00Z', '2026-12-01T00:00:00Z', 'test-batch-0010')));
select pg_temp.chk(pg_temp.w(format($$update integration.quarantine_record set status = 'replayed', replayed_in_batch = %L where quarantine_id = %s returning status$$, pg_temp.k('b5'), pg_temp.k('q2'))) = 'replayed',
                   'worker marks a replay-requested record replayed by its replay batch');

-- ============ 8. Structural ============
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants where grantee = 'omnispace_worker'
                     and table_schema = 'integration' and privilege_type in ('DELETE','TRUNCATE')), 'worker can delete nothing in integration');
select pg_temp.chk(not has_table_privilege('omnispace_worker', 'integration.sync_checkpoint', 'INSERT')
               and not has_table_privilege('omnispace_worker', 'integration.sync_checkpoint', 'UPDATE'), 'worker writes checkpoints only through advance_checkpoint');
select pg_temp.chk((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'integration' and c.relkind in ('r','p') and not c.relrowsecurity), 'every integration table has RLS enabled');
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants where grantee in ('anon','authenticated')
                     and table_schema = 'integration' and privilege_type <> 'SELECT'), 'signed-in users have read-only grants on integration tables');
select pg_temp.chk((select rolcanlogin = false from pg_roles where rolname = 'omnispace_worker'), 'worker role is still NOLOGIN (D3 undecided)');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M3_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
