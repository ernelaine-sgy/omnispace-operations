# OmniSpace backend architecture (as built)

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

## Data flow (as built; everything right of the gateways is local-tested and not yet deployed: D23-D26)

There is no separate ETL server and no Python worker. The only synchronization path is this one:

```
store's Supabase project                         central Supabase project (icoygxjegprsfnilrolq)
  omnispace_api adapter (020, contract v1.3)
  <- omnispace_sync gateway (030, allow-listed   pg_cron, every 5 min --> Edge Function sync-runner (Deno)
     sync user, read-only)                          | signs in to each due store with its publishable key + sync user
  <==== HTTPS Data API (meta, get_page) ==========  | (password read from Vault by the worker role only)
                                                    v  every statement runs as omnispace_worker (NOLOGIN)
                                                  integration: batches, checkpoints, watermarks, sync log, quarantine
                                                    --> integration.load_page --> raw_record + core dims/facts
                                                    --> reconciliation vs source control totals (PHP 1.00)
                                                    --> reporting.refresh_changed --> daily summaries + views
                                                  api views / api.olap / admin RPCs (RLS, MFA for admin writes)
                                                    --> Next.js app on Vercel (supabase-js, publishable key only)
                                                         Dashboard (M7) and Data Integration (M7) screens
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
| Anything live beyond migrations 1-20 | Owner approvals D23 (M4), D24 (M5), D25 (M6), D26 (M7) |
| Real-token proof of Auth/RLS through the Data API | D18 (expose `api`), then D19 |
| ZPU anything beyond a pending registry row | Source inspection and code approval (D9) |
| Retention of batches, logs and quarantine | D20 |
| Organizations, BI Analytics, Report Center, User Management, Activity Logs, Settings screens | Later milestones (pages exist as placeholders) |
