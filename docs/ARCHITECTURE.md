# OmniSpace backend architecture (as built)

> **Update, 2026-12-19.** Much of the "not built yet" table below is now live: migrations 1 to 33 (except 30) are on
> the central project, and the warehouse loads through `bridge/central_sync.sh` from GitHub Actions. Phase 1 of the
> enterprise BI roadmap (migrations 40 to 42: KPI definitions, returns policy, profit bridge, drill-through, insights,
> actions and notifications) is built and tested locally; see [ADR 0009](adr/0009-decision-support-phase1.md) and
> [decision-support.md](decision-support.md). The sections below describe the original foundation.

This describes what is actually in the central Supabase project (`icoygxjegprsfnilrolq`), not the schema names
suggested in the original master prompt. The project owner approved keeping these schemas on 2026-12-13.

## Schemas

| Schema | Purpose | Reached by the browser? | Prompt's equivalent |
|---|---|---|---|
| `public` | **Kept empty on purpose.** Supabase exposes it to the Data API by default, so anything put there is one grant away from the internet. | No objects | (`public`) |
| `api` | The only schema meant for the Data API: `security_invoker` views and `SECURITY DEFINER` RPCs. RLS on the underlying tables still applies. | Yes, signed-in users only | part of `public` |
| `app` | Users and platform settings: `profiles` (role, active flag, preferences), `system_settings` (validated allow-list) | Only through `api` | part of `control` |
| `org` | Organization registry, source systems, connection configuration (Vault secret *reference* only), capability snapshots, connection checks | Only through `api` | part of `control` |
| `integration` | Synchronization: batches, checkpoints (composite cursor), sync log, quarantine. Staging tables will also live here once their grain is approved. | Only through `api` | `staging` + sync parts of `control` |
| `core` | Conformed and snowflaked dimensions, six facts, FX, category map, source control totals (galaxy schema, System Documentation 18/20). Written only by `integration.load_page` (ADR 0006). Built and tested locally (M4); not applied live (D23). | Only through `api` | `warehouse` |
| `reporting` | Daily summaries (20.7), KPI views, OLAP source view; rebuilt for changed dates after each load (ADR 0007). Built and tested locally (M5). | Only through `api` | `warehouse` (marts) |
| `decision` | Insight rules, insights, actions and their append-only history (ADR 0009). Written only through `api` functions and `decision.evaluate()` (worker). Built and tested locally; not applied live. | Only through `api` | (new, specification 05 and 09) |
| `audit` | Append-only audit log. UPDATE, DELETE and TRUNCATE are blocked by privileges and by triggers. | Only through `api` | `audit` |

Why not the prompt's names: the prompt allows a better arrangement when justified. Here the reasons are security
(`public` stays empty and only `api` is exposed) and clearer ownership (users vs organizations vs sync).

## Roles

| Role | What it is | Can do |
|---|---|---|
| `anon` | Not signed in | Nothing at all: no usage on `api`, no table grants, no function execute |
| `authenticated` + inactive profile | Signed up, not yet approved | Sees only its own profile |
| `authenticated` + active Executive | Approved user | Reads organizations, connections (no endpoint/secret columns), source systems, batch status, checkpoint freshness, user list; changes own preferences. **No audit log** (migration 20) |
| `authenticated` + active Super Admin | Approved administrator | Everything an Executive can, plus the audit log, sync log and quarantine; admin RPCs (activate/deactivate users, change roles, change settings, review quarantine) **only with an MFA (aal2) session** |
| `omnispace_worker` | ETL worker. **NOLOGIN** (no password). The sync-runner Edge Function connects with the server-side DB URL and runs every statement after `SET LOCAL ROLE omnispace_worker` (ADR 0008) | Creates and advances batches, writes sync logs and quarantine, advances checkpoints through `integration.advance_checkpoint` only. No DELETE anywhere, no access to profiles, settings or audit rows |
| Database owner | Migrations and owner-only procedures | `app.bootstrap_super_admin`, real-token test setup/teardown |

Role authority lives in `app.profiles`, never in JWT claims or user metadata. Deactivation takes effect on the next request.

## Data flow (target; only the left part exists)

```
org Supabase project: adapter (omnispace_api) <- gateway (omnispace_sync, allow-listed sync user)
   --(HTTPS Data API: publishable key + sync user token, contract v1.3)--> Edge Function (D4) --> central DB
   worker --> integration.sync_batch / sync_log / quarantine_record / sync_checkpoint     (built, Milestone 3)
   worker --> integration staging tables                                                 (not built: grain open)
   pg_cron (5 min) --> Edge Function sync-runner (as omnispace_worker) --> org gateways (HTTPS)                (M6, local)
   runner --> integration.load_page --> raw_record + core dimensions/facts (+ quarantine, reconciliation)   (M4, local)
   core --> reporting.refresh_changed --> daily summaries + views --> api views / api.olap --> Next.js      (M5, live)
   bridge/central_sync.sh --> decision.evaluate() --> decision.insight + app.notification --> Action Center (m42, local)
```

## Synchronization model (Milestone 3)

- **Batch** = one run of one contract entity (`order_lines`, `returns`, `products`, `inventory_snapshots`, `expenses`,
  `targets`, `control_totals`) for one source system, with the contract request window `updated_since`, `after_key`
  and a fixed `updated_until` boundary. Lifecycle `queued -> running -> succeeded | partial | failed`, or `-> cancelled`.
  Finished batches are immutable. At most one queued or running batch per source system and entity.
  An `idempotency_key` makes batch creation safe to repeat.
- **Checkpoint** = last composite cursor `(updated_at, key)` per source system and entity. It moves only through
  `integration.advance_checkpoint`, never backwards, comparing keys byte-wise (`collate "C"`) exactly as the adapters order pages.
- **Sync log** = append-only operational detail; top-level secret-looking keys are rejected.
- **Quarantine** = rejected records kept with payload and reasons; cannot be edited or deleted. Super Admins review
  them (discard/resolve with a note, request or cancel replay); the worker marks them replayed only via a replay batch.

## Not built yet, and why

| Item | Blocked by |
|---|---|
| Worker login, connection configuration RPCs, triggering a sync, retry/replay/backfill execution | D4 (runtime, decided, not built) |
| Staging tables, warehouse dimensions and facts, exchange rates | Fact grain (D1, D2, D10), FX source (D11) |
| Reconciliation | Tolerance (D12) |
| ZPU anything beyond a pending registry row | Source inspection and code approval (D9) |
