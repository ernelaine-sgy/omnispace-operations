-- Central clean-up after the hand-made ProGear (PSG) load of 20 Dec 2026, 17:40 to 21:20 UTC. Run by
-- .github/workflows/history-import.yml before ProGear's history package is loaded. It:
--   * closes the 4 batches that load wrote as "running" (made-up counts, nothing loaded under them);
--   * removes what it wrote directly, outside the loader: 267 ProGear returns and 1,081 daily control totals under
--     those batches, 849 PSG-HIST-OP06B products and variants, and 40 KpopHAVEN KPH-... products;
--   * removes ProGear's 15 Dec practice leftovers (stock snapshots, expenses, targets) and discards the practice
--     load's open quarantine records; drops ProGear's reconciliation results (recomputed after the import);
--   * marks ProGear's dates from 1 Dec 2023 for the summary rebuild that the import runs next.
-- One transaction; each step stops everything if it would remove more rows than were counted on 21 Dec 2026.
-- Runs only while something from that load is left, so running it twice is safe.
set statement_timeout = 0;
do $$
declare n int;
  fake uuid[] := array['11111111-2024-4000-8000-000000000001', '11111111-2024-4000-8000-000000000002',
                       '11111111-2024-4000-8000-000000000003', '22222222-2024-4000-8000-000000000001']::uuid[];
begin
  -- Runs only while something the hand-made load wrote is still there, so a second run changes nothing.
  if not exists (select 1 from integration.sync_batch where batch_id = any (fake) and status = 'running')
     and not exists (select 1 from core.fact_returns where batch_id = any (fake))
     and not exists (select 1 from core.source_control_total where batch_id = any (fake)) then
    raise notice 'nothing left from the 20 Dec hand-made load';
    return;
  end if;
  update integration.sync_batch set records_received = 0, records_accepted = 0, records_processed = 0
   where batch_id = any (fake) and status = 'running';
  perform integration.finish_batch(batch_id, 'MANUAL_LOAD_ABANDONED', false)
     from integration.sync_batch where batch_id = any (fake) and status = 'running';

  delete from core.fact_returns where batch_id = any (fake);
  get diagnostics n = row_count; if n > 267 then raise exception 'at most 267 hand-made returns expected, found %', n; end if;
  delete from core.source_control_total where batch_id = any (fake);
  get diagnostics n = row_count; if n > 1081 then raise exception 'at most 1,081 hand-made control totals expected, found %', n; end if;

  delete from core.dim_product_variant where org_key = 1 and source_variant_id like 'PSG-HIST-OP06B-V-%';
  get diagnostics n = row_count; if n > 849 then raise exception 'at most 849 hand-made variants expected, found %', n; end if;
  delete from core.dim_product where org_key = 1 and source_product_id like 'PSG-HIST-OP06B-V-%';
  get diagnostics n = row_count; if n > 849 then raise exception 'at most 849 hand-made ProGear products expected, found %', n; end if;
  delete from core.dim_product where org_key = 2 and source_product_id like 'KPH-%'
     and updated_at >= '2026-12-20 17:40+00' and updated_at < '2026-12-20 17:55+00';
  get diagnostics n = row_count; if n > 40 then raise exception 'at most 40 hand-made KpopHAVEN products expected, found %', n; end if;

  delete from core.fact_inventory_snapshot where org_key = 1 and batch_id in
    (select batch_id from integration.sync_batch where org_key = 1 and queued_at < '2026-12-16');
  get diagnostics n = row_count; if n > 2610 then raise exception 'at most 2,610 practice snapshots expected, found %', n; end if;
  delete from core.fact_expenses where org_key = 1 and batch_id in
    (select batch_id from integration.sync_batch where org_key = 1 and queued_at < '2026-12-16');
  get diagnostics n = row_count; if n > 17 then raise exception 'at most 17 practice expenses expected, found %', n; end if;
  delete from core.fact_targets where org_key = 1 and batch_id in
    (select batch_id from integration.sync_batch where org_key = 1 and queued_at < '2026-12-16');
  get diagnostics n = row_count; if n > 3 then raise exception 'at most 3 practice targets expected, found %', n; end if;
  delete from integration.reconciliation where org_key = 1;
  get diagnostics n = row_count; if n > 1200 then raise exception 'at most 1,200 reconciliation results expected, found %', n; end if;
  update integration.quarantine_record set status = 'discarded', reviewed_at = now(),
         reviewed_by = (select id from app.profiles where role = 'super_admin' and is_active order by created_at limit 1),
         review_note = 'Practice data removed on 20 Dec 2026 (sync recovery)'
   where org_key = 1 and status = 'open' and batch_id in
    (select batch_id from integration.sync_batch where org_key = 1 and queued_at < '2026-12-16');
  get diagnostics n = row_count; if n > 22454 then raise exception 'at most 22,454 open practice quarantine records expected, found %', n; end if;

  insert into integration.changed_date (org_key, fact, date_key)
  select 1, f, to_char(d, 'YYYYMMDD')::int
    from unnest(array['sales', 'returns', 'expenses']) f,
         generate_series('2023-12-01'::date, '2026-12-21'::date, interval '1 day') d
  on conflict do nothing;
  -- The summaries are rebuilt and every control date reconciled by loader/import_history.py right after this.
end $$;
