# OmniSpace warehouse loader: test report

Date: 13 Dec 2026, updated 16 Dec 2026 for loader version 0.2.0 (withheld lines and expired windows, see the
first section). Loader version 0.2.0. Every test ran on a disposable local PostgreSQL 16 with made-up data. No store database was
contacted. The only change to a real project is the empty warehouse schema on the demo project (see the end
of this report).

## Result

- **End-to-end suite:** 153 of 153 checks passed (KPOP, ZPU, a fault-injection store and KpopHAVEN's adapter
  3.3) (`tests/test_output.txt`). The 112 checks of version 0.1.0 still pass unchanged.
- **Mutation check:** 19 of 19 deliberate bugs caught (`tests/mutants_output.txt`). Each mutant is a copy of the loader with one
  deliberate bug; the suite must fail on every one.

## Version 0.2.0: withheld lines and expired windows

**Withheld lines.** KpopHAVEN's adapter 3.2 and 3.3 count lines it withholds in its daily control totals, so
0.1.0 showed a difference on every such date. Tested with the fault-injection store (one line withheld, its
control total counting it) and with KpopHAVEN's real 3.3 package (`011`, `020` v3.3, `030`) on the corrected
schema with the fictional orders, where the adapter itself withholds one line on 12 Dec:

- A warehouse without `002` (today's demo-project shape) syncs and reconciles exactly as before, and
  `import-withheld` there is refused with the file to apply. `002` runs twice without error.
- Before an export, exactly the dates with withheld lines are differences. After importing the store's per-date
  export, every date reconciles at tolerance 0.00, the reconciliation shows store = warehouse + withheld on that
  date, and the history keeps the change from difference to match; running reconciliation again adds no rows.
- On the 3.3 store, the export made with the SQL in the README (one repeatable-read read after `publish_all()`)
  makes every date match at tolerance 0.00, and an independent count (warehouse lines plus `v_withheld`, not
  using the loader) equals the control totals on every date.
- A wrong amount in the export shows as a difference (exit 2); six kinds of malformed file are refused whole
  (exit 1) and change nothing; an empty export replaces the earlier one. `import-withheld` prints counts only.
- The optional `withheld_lines` / `withheld_net_sales` fields on a control-total record reconcile the date and
  win over a disagreeing export; malformed values quarantine that control total with named reasons.
- ZPU on a warehouse with `002`: every date matches with nothing withheld, and a second run adds no history.

**Expired windows.** KpopHAVEN's 3.3 answers `WINDOW_EXPIRED` (HTTP 410) for a window older than its
seven-day retention; 0.1.0 kept that window open and asked for it again on every run. Tested with the
fault-injection store and with the real 3.3 adapter (retention set to 0 for one publish, so the open window
really expires and `get_page` itself refuses it):

- After a crash leaves a window open, the next run asks for the expired window once, closes that batch as failed
  with `WINDOW_EXPIRED`, and reads a fresh window from the last checkpoint (same start, no cursor, no end). The
  run finishes ok, the warehouse equals a full fresh read (both changes made meanwhile included), the checkpoint
  is the fresh window's end and never the expired one's, and nothing is left open.
- If the fresh window expires too, the run fails after two calls with no loop, the other entities still load, the
  checkpoint is unchanged, and the next run reads a fresh window and finishes ok. A `replay-window` that expires
  fails clearly and is not restarted.
- The public Actions log shows only `WINDOW_EXPIRED` with a fixed explanation, no dates or figures.

Five new deliberate bugs (withheld lines ignored, record fields ignored, 410 treated as a generic error, no fresh
window, expired window kept open) are each caught.

## What was tested in 0.1.0

**K-POP HAVEN PH, end to end through the real gateway.** A local store was built from the corrected KPOP
schema, then `010`, `020` and `030` were installed and filled with the fictional orders used in the 020 tests
(61 orders). The loader reached it over HTTP through a local stand-in for Supabase's sign-in and Data API that
calls the real `omnispace_sync.meta()` and `get_page()` as the signed-in sync user. Expected values were read
straight from the adapter, never from the loader.

- First sync with the gateway's own default window (now minus 60 s): every entity equals the adapter's records
  exactly, over many pages of 7 rows with same-millisecond rows split across page boundaries; returns, expenses
  and targets are recorded as "not available" rather than as zero.
- Reconciliation reports 12 Dec as a mismatch (one line short), because the adapter withholds order o10 whose
  discount exceeds its goods. The run ends with "needs attention", not "ok".
- A second sync right after changes nothing.
- Incremental sync after edits, a cancelled order, a reclassified order, a deleted line and a deleted variant:
  changes and tombstones arrive and the daily totals still match.
- A late commit 5 minutes behind the last window is caught by the 15-minute overlap; one 40 minutes behind is
  missed by a normal sync and repaired by `replay-window`.
- Wrong password, wrong publishable key, a sync user removed from the allow-list (gets "OmniSpace sync access
  denied"), a session that expires mid-run (the loader signs in again), two HTTP 503 answers (retried), a crash
  part-way (the next run resumes the same batch from its cursor), a second loader at the same time (refused),
  and rebuilding deleted warehouse rows from stored pages (`replay-raw`, run twice).
- The command line with credentials in environment variables: `init-warehouse` twice, `check`, `sync` (exit 2
  with the 12 Dec difference), `report`. No password, key or session token appears in logs or output.

**A second made-up store (PSG)** served by the contract's own reference paging, to inject faults a real
adapter should not produce: same-millisecond rewrite replaces the stored row; an older re-send is ignored and
counted as stale; tombstones on cancelled and completed lines; a 5.00 control-total difference is a mismatch
and a 0.50 one passes with the difference kept; nine kinds of broken record (discount above gross, wrong
organization, number instead of money text, email as customer, hour 24, missing product, card digits in
payment method, a 2019 date, a cost given while cost is marked "not tracked") plus a phone number in a product name are quarantined with
their reasons while the valid record on the same page loads, and re-sent broken records are counted, not
duplicated; six kinds of bad page (wrong count, wrong order, wrong cursor, duplicate key, wrong entity, wrong
version) stop that entity without moving its watermark, and it resumes once fixed; a 501 is recorded as not
implemented; an entity declared unsupported that still sends data is refused; meta with another contract
version stops the run.

**Isolation.** The same line key and product id in KPOP and PSG are stored separately, and loading PSG changes
nothing of KPOP's. A connection registered as ZPU that reaches KPOP's project is stopped by
`ORG_CODE_MISMATCH` before anything loads.

**ZPU Computers PH, end to end through the real gateway.** A local store was built from `zpu_final_schema.sql`
(SHA-256 fca95b99…aa04) with ZPU's `010`, `020` and `030` and the fictional rows from the ZPU 020 tests,
including one order placed through ZPU's own `place_order()`. ZPU's own store suite still passes 150 of 150 on
this schema. Through the loader: all six offered entities equal the adapter's records exactly, targets are
recorded as not available, and every date reconciles (VAT taken out on both sides). After a test order is
excluded, a line deleted, a return rejected and a status changed, the next sync matches the adapter again,
tombstones land, every date still reconciles, and loading ZPU changes nothing of KPOP's.

## Gaps found in the contract and store scripts

1. **Fixed: KPOP 020 did not re-stamp an order's other lines when one line was deleted.** The remaining line is
   renumbered and its discount and shipping shares re-split, but its `source_updated_at` stayed old, so no
   incremental sync could see it. 020 version 2.1 adds the order's latest line deletion to each line's stamp;
   the KPOP 020 suite now passes 93 of 93 with a new check and a ninth deliberately broken copy, and the loader
   suite checks that a normal sync now picks the change up. Stores need version 2.1. ZPU's 020 does not have this gap: its line records don't depend on each other.
2. **KPOP 020: an order moved back to "development" is not tombstoned** (known limit in 020). Its lines stay in
   the warehouse; the daily reconciliation flags the day.
3. **Commits that land more than 60 s after their timestamp** can be missed by a window that has passed (known
   limit in 020). The loader's 15-minute overlap covers ordinary cases; longer delays need `replay-window`.
4. **The contract has no way to fetch the adapter's own list of withheld orders** (for example o10). Since 0.2.0
   the loader takes per-date withheld totals from the store (an export, or optional fields on control totals),
   so the days match; it still does not know which order was withheld.
5. **The contract does not say whether a tombstone must keep the line's last status.** KPOP sends deleted lines
   as "Cancelled"; the loader excludes every tombstone from net sales whatever its status.

## Files checked

| File | SHA-256 |
|---|---|
| KPOP_HAVEN_PH_FINAL_SCHEMA_CORRECTED.sql | d87cc3f02c8e7ab4d55b6b5cb9943953e6e1c1a6b2a58f486909fdf3e915eeb3 |
| KPOP 010_kpop_change_tracking.sql | 955283e3121a004baf6f4c8e71c0b18cb6e2bd92aedd072822802155de5c57e5 |
| KPOP 020_omnispace_api_adapter.sql (version 2.1) | 596f08ef6a74e1ec6b85736ad417c34b28bfc3dc120efb8e6888f86b9fa0b8d8 |
| zpu_final_schema.sql | fca95b9954c122d0c8114056982ad6fb1b1542c7b6a5f9b30c437226bbd7aa04 |
| ZPU 010 / 020 / 030 | unchanged; checksums in the ZPU test report |
| KPOP 030_omnispace_sync_access.sql | f2818ab668a7154cf658edd7aa42eeb0158bc94ca7ecb87fbb10ba503d955c0a |
| KPOP 3.3 011_kpop_change_queue.sql | db65ca7b405f88bec6e79437fa51ff8de211405d93eef3e3427d4fd031584cc2 |
| KPOP 3.3 020_omnispace_api_adapter.sql | e7d07f5e7668d8eb8f11c042d4a27c3afe44fbb82900cad249e0ef183d92a3fa |
| KPOP 3.3 030_omnispace_sync_access.sql | cd62339a32a5f07d90d35d7454544b4304f93ee36b6131b6c0ce8b574fd60a8a |
| omnispace-contract-v1.3.schema.json (copied unchanged into the loader) | 2a5d66ef7fef9b194570562bc983fe539325531403bd0a5e46c1e0761ecad69d |

## Warehouse tables on the demo project (created 13 Dec 2026)

Migration `omnispace_wh_warehouse_tables` created schema `omnispace_wh` from `sql/001_warehouse_supabase.sql`:
16 tables and 2 views, structure only. The one set of rows is the three organization codes (KPOP, ZPU, PSG)
the loader needs to accept a store; no sales data. Read-back: RLS is on for all 16 tables with no policies,
`anon` and `authenticated` have no access to the schema or any table, and `omnispace_wh` is not in the Data
API's exposed schemas. The demo schemas (`org_*`, `api_*`) were not touched. Supabase's security check shows
only the expected note "RLS enabled, no policy" for these tables.

Undo: `drop schema omnispace_wh cascade;` (removes only these tables and views).

## Before the first real test sync

1. For each store: `010`, `020` (KPOP: version 2.1) and `030` installed, a sync user created and added to
   `omnispace_sync.allowed_user`.
2. For each store, set as environment variables where the loader runs: project URL, publishable key, sync email
   and password; and `OMNISPACE_WAREHOUSE_DSN` for the demo project's database. Then run `check` before the
   first `sync`.
3. For KpopHAVEN on adapter 3.2 or 3.3: apply `sql/002_withheld_lines.sql` to the warehouse once, and have the
   store send its per-date withheld export (README, "Withheld lines") or add the two optional fields to its
   control totals. Without either, dates with withheld lines show as differences.

## How to rerun

```
python3 -I tests/run_loader_tests.py --loader-dir . --kpop-schema <KPOP schema> --stubs <supabase_stubs.sql> \
  --kpop-010 <010> --kpop-020 <020> --kpop-030 <030> \
  --zpu-schema <zpu_final_schema.sql> --zpu-010 <010> --zpu-020 <020> --zpu-030 <030> --contract-dir <contract folder> --host <socket dir> --port <port> \
  --kpop33-011 <3.3 011> --kpop33-020 <3.3 020> --kpop33-030 <3.3 030>   # optional: the KpopHAVEN 3.3 section
python3 -I tests/run_mutants.py <same arguments without --loader-dir>
```
