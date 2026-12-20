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
