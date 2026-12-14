# Warehouse to central bridge

The GitHub Actions loader (`loader/`, `warehouse-sync.yml`) fills `omnispace_wh` in the source-staging project. The
site reads the central project (`api` views over `core` and `reporting`). This bridge closes that gap (spec gap L2,
decision D26) without touching the loader.

After each successful warehouse-sync run, `central-sync.yml` runs `bridge/central_sync.sh`. For each approved or
provisional organization and each entity, it:

1. reads the warehouse rows loaded since the last bridge run (`loaded_at` marker kept in `integration.sync_log`),
2. opens one central batch and passes the original contract records, page by page, to `integration.load_page`
   as `omnispace_worker`, so every central validation, quarantine and reconciliation rule applies unchanged,
3. moves the sync checkpoint forward only when a page is past it, finishes the batch, then refreshes the
   reporting layer.

Sample and real labels travel inside each record, unchanged.

## Setup (owner)

- Central migrations 21 to 29 and 31 applied (D23 to D25, D26).
- Repository secret `OMNISPACE_CENTRAL_DSN`: the central project's Session pooler connection string.
- Repository variable `OMNISPACE_CENTRAL_SYNC_ENABLED` = `true`. Until then the workflow runs only by hand.

Organizations: `OMNISPACE_BRIDGE_ORGS` (default `KPOP PSG`). An organization that is still pending centrally (ZPU)
is skipped with a message.

## Tests

`bash bridge/test_bridge.sh` builds two disposable local databases and runs 28 checks (full copy, idempotent rerun,
corrections and deletions, late records, quarantine, reconciliation, bad input, unreachable database). Logs carry
only organization, entity and status, because Actions logs on this repository are public.
