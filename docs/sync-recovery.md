# Sync recovery: reading an organization's history again

## What went wrong on 20 Dec 2026

- **ProGear (PSG) only got December.** The warehouse loader's first load starts at `OMNISPACE_INITIAL_SINCE`, and
  the workflow defaulted it to 1 Dec 2026 00:00 Manila. ProGear's real store was connected on 20 Dec, so its first
  load read only records changed since 1 Dec: 7 sale lines. Everything older (ProGear's sales from Dec 2025 on, and
  any history loaded into ProGear's store) was never asked for, and the hourly sync never goes back before its
  watermark.
- **Batches left "running" block loads.** `integration.sync_batch` allows one running batch per source and entity.
  A batch that stays running (a crashed run, or a row written by hand) makes the next bridge load for that entity
  fail.
- **KpopHAVEN (KPOP) stops at the store's door.** Since its store connection changed, every run ends with
  `GATEWAY_ERROR ... HTTP 406 Invalid schema: omnispace_sync`: the store's Data API does not expose the gateway
  schema. Only the store's project can fix that (Project Settings > Data API > Exposed schemas, add
  `omnispace_sync`, with the gateway script installed).

## What changed in the code

- `warehouse-sync.yml` defaults `OMNISPACE_INITIAL_SINCE` to 1 Dec 2023 00:00 Manila, so an organization's first
  load brings its whole history. Entities that already have a watermark are not affected.
- `warehouse-sync` has a third command, **replay**, with two inputs: `replay_orgs` (for example `PSG`) and
  `replay_since` (default `2023-11-30T16:00:00.000Z`). It runs the loader's `replay-window` for those
  organizations: every record changed since that time is read again and stored, the hourly watermark stays where
  it is, and central-sync copies what was stored afterwards. Only organizations in `OMNISPACE_ORGS` can be
  replayed. The database size limit (`OMNISPACE_MAX_DB_MB`) applies as for a sync.
- The bridge (`bridge/load_entity.sql`) closes a batch that has been running for more than 30 minutes as failed
  (`STALE_BATCH`) before it opens its own, and writes a warning to the sync log.
- The public Actions log explains the KPOP error in one sentence.

## Reading ProGear's history again

1. Remove the old practice rows first, so the history is not mixed with them (central and warehouse SQL, run once,
   kept outside the repository).
2. Actions > warehouse-sync > Run workflow: command `replay`, replay_orgs `PSG`, replay_since as given.
3. central-sync starts by itself after it and copies the new rows into the central warehouse.
4. Check: ProGear's sale lines, first and last sale date, and that the dashboard total equals the OLAP total.

## ProGear's history package (21 Dec 2026)

ProGear's store holds only its 18 live sales; its live gateway leaves the historical orders (PG-OPS-SALE-...) out
on purpose. ProGear's developer exported them as `ProGear_PSG_Historical_Import_2024-2026.zip`: contract records
from 1 Dec 2023 to 20 Dec 2026 (61,313 sale lines, 271 returns, 1,116 daily control totals, 849 variants,
14,838 receipt lines, 142,047 stock movements), labelled historical_synthetic by ProGear.

`history-import` (Actions > history-import > Run workflow) loads it:
1. `check` downloads it from the link in the secret `OMNISPACE_PSG_HISTORY_URL`, verifies the zip's SHA-256 and
   every file's checksum, and reads the central database. Nothing changes.
2. `run` first runs `loader/recovery/2026-12-20_psg_central_cleanup.sql` and `..._warehouse_cleanup.sql` (they undo
   the hand-made load of 20 Dec and remove ProGear's old practice rows; a second run changes nothing), then
   `loader/import_history.py`: v1.3 records through `integration.load_page` (validation, quarantine, reporting marks),
   v1.4 records upserted by key, summaries refreshed, every control date reconciled. Live sales are kept; a day's
   control total also counts the store's own sales that day. Live sync checkpoints do not move.

Tested on a local copy built from every migration: all 1,116 days reconcile, and the daily summary equals the sum
of completed lines.
