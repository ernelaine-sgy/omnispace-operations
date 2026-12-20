-- Central side of the warehouse bridge (bridge/central_sync.sh). Runs in the CENTRAL database for one organization
-- and one contract entity. Standard input carries the records the warehouse loader stored or replaced since the
-- bridge's last run: one line per record, "<contract v1.3 record as JSON><0x02><loaded_at>".
--
-- It does what the sync runner does with a gateway page (supabase/functions/sync-runner/runner.ts):
--   open_batch -> load_page per page of at most :page_size records -> record_cursor -> finish_batch -> sync_log.
-- Every call into the warehouse runs after SET LOCAL ROLE omnispace_worker, so the bridge can do no more than the
-- runner can. Only the temporary tables are touched as the connecting role.
--
-- Why the warehouse's loaded_at and not source_updated_at decides what is new: the loader can store a record late
-- (a missed hourly run, a late commit at the store), with a source_updated_at older than the bridge's last run.
-- Each run therefore sends what the warehouse stored since the last run, and the batch window is the span of
-- source_updated_at in that set. A record older than the central checkpoint still loads (the corrections rule in
-- integration._apply decides); only the checkpoint cursor is left where it is, because it never moves backwards.
--
-- psql variables (set by central_sync.sh): org_key, ssk, entity, run_type, page_size.
-- Prints one line: "<entity> <status>" (no counts, no data: the repository's job logs are public).
\set ON_ERROR_STOP on
\set QUIET on
set client_min_messages = warning;

create temp table bridge_staging (rec jsonb not null, loaded_at timestamptz not null);
-- CSV with quote and delimiter characters that never occur in JSON text: no backslash processing.
\copy bridge_staging (rec, loaded_at) from pstdin with (format csv, quote e'\x01', delimiter e'\x02')

-- A record without a usable cursor still goes to load_page, which quarantines it with its reasons.
create temp table bridge_rows as
select rec, loaded_at,
       case when integration._ts_ok(rec -> 'source_updated_at') then (rec ->> 'source_updated_at')::timestamptz end as t,
       integration._record_key(:'entity', rec) collate "C" as k
  from bridge_staging;

select count(*) > 0 as bridge_has_rows from bridge_rows \gset
\if :bridge_has_rows
\else
  -- Nothing new: no batch, so an idle run leaves no empty batches behind.
  \echo :entity nothing_new
  \quit
\endif

select to_char(coalesce(min(t), now() - interval '1 day') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') as bridge_since,
       to_char(coalesce(max(t), now()) at time zone 'UTC' + interval '1 millisecond', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') as bridge_until,
       to_char(max(loaded_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as bridge_loaded_until
  from bridge_rows \gset

-- Pages in cursor order. record_cursor only for a page whose last cursor is past the central checkpoint.
create temp table bridge_pages as
with n as (
  select *, (row_number() over (order by t nulls first, k nulls first) - 1) / :page_size as pn from bridge_rows
)
select pn,
       jsonb_build_object('entity', :'entity', 'contract_version', '1.3', 'count', count(*),
                          'data', jsonb_agg(rec order by t nulls first, k nulls first)) as page,
       (array_agg(to_char(t at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') order by t desc nulls last, k desc nulls last))[1] as last_t,
       (array_agg(k order by t desc nulls last, k desc nulls last))[1] as last_k
  from n group by pn;
alter table bridge_pages add column move_cursor boolean;
update bridge_pages p set move_cursor = p.last_t is not null and p.last_k is not null and not exists (
  select 1 from integration.sync_checkpoint c
   where c.source_system_key = :ssk and c.entity = :'entity'
     and (p.last_t::timestamptz, p.last_k collate "C") <= (c.cursor_updated_at, c.cursor_key collate "C"));

-- A batch left 'running' for this source and entity (a run that crashed, or a row written by hand) blocks every new
-- batch through sync_batch_one_active_idx, so this load would fail. The bridge runs in the warehouse-sync concurrency
-- group and a sync-runner page call is far shorter than this, so one still running after 30 minutes is abandoned:
-- close it as failed (no checkpoint moves) and say so in the sync log.
begin;
set local role omnispace_worker;
with stale as (
  select batch_id from integration.sync_batch
   where source_system_key = :ssk and entity = :'entity' and status = 'running'
     and started_at < now() - interval '30 minutes'
), closed as (
  select batch_id, integration.finish_batch(batch_id, 'STALE_BATCH', false) from stale
)
insert into integration.sync_log (org_key, batch_id, level, event, message, details)
select :org_key, batch_id, 'warning', 'sync.batch_closed_stale',
       :'entity' || ': a batch left running for over 30 minutes was closed as failed (warehouse bridge)',
       jsonb_build_object('entity', :'entity', 'source', 'warehouse_bridge', 'failure_code', 'STALE_BATCH')
  from closed;
commit;

begin;
set local role omnispace_worker;
select integration.open_batch(:org_key::smallint, :ssk::smallint, :'entity', :'run_type', :'bridge_since'::timestamptz,
                              null, :'bridge_until'::timestamptz) as bridge_batch \gset
commit;

\o /dev/null
select format('begin; set local role omnispace_worker; select integration.load_page(%L::uuid, %L::jsonb); %s commit;',
              :'bridge_batch', page::text,
              case when move_cursor then format('select integration.record_cursor(%L::uuid, %L::timestamptz, %L);',
                                                :'bridge_batch', last_t, last_k) else '' end)
  from bridge_pages order by pn
\gexec
\o

begin;
set local role omnispace_worker;
select integration.finish_batch(:'bridge_batch'::uuid, null, true) ->> 'status' as bridge_status \gset
-- wh_loaded_until: where the next run starts reading the warehouse.
insert into integration.sync_log (org_key, batch_id, level, event, message, details)
values (:org_key, :'bridge_batch'::uuid, case when :'bridge_status' = 'partial' then 'warning' else 'info' end,
        'sync.batch_finished', :'entity' || ': ' || :'bridge_status' || ' (warehouse bridge)',
        jsonb_build_object('entity', :'entity', 'status', :'bridge_status', 'source', 'warehouse_bridge',
                           'wh_loaded_until', :'bridge_loaded_until'));
commit;
\echo :entity :bridge_status
