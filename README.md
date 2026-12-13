# OmniSpace Operations Analytics Platform: backend-first

Central, read-only analytics platform over three independent organizations (PSG, KPOP, ZPU pending).
Stack: Supabase (PostgreSQL, Auth, RLS) · Python ETL worker · Next.js on Vercel (later).
Architecture as built: [docs/architecture.md](docs/architecture.md). Open decisions: [docs/open-decisions.md](docs/open-decisions.md).

## Status (central project `icoygxjegprsfnilrolq`)
"Tested" means the test was executed and passed, with output saved in `docs/evidence/`.

| Feature | Status | Evidence | Remaining issues |
|---|---|---|---|
| Database schemas | Tested | M1 local 63/63, live 63/63 | none |
| Organization registry | Tested | M1/M3 local + live; ZPU pending row and its guard tested | ZPU source inspected, 9 decisions open (D9, `docs/source-inspection/zpu.md`); PSG code provisional (D21) |
| Authentication | **Implemented** | Signup trigger and profile model tested with SQL-level impersonation (M2 74/74 live) | **Real-token test not yet run (D19)** |
| Roles and permissions | **Implemented** | M2 74/74 live, 11/11 deliberate breaks caught; audit log Super Admin only (migration 20) | Same: needs the real-token run |
| RLS | **Implemented** | Policies on every table; advisors clean; M1–M3 live | Same: needs the real-token run |
| Data API exposure of `api` | **Not verified** | Cannot be read from SQL | Owner must expose `api` (D18), then the real-token test checks it |
| Source configuration | Tested (local) | Registry live (M3). Connection setup RPCs (Super Admin, MFA, audited; password in Vault) in migration 29, tested locally | Not deployed (D25) |
| Source-side sync gateway (`source_side/030`) | Tested (local) | 43/43 checks per store on ProGear and KpopHAVEN, empty-fixture self-test, 11/11 deliberate breaks caught (`docs/evidence/sync_access_local_run.txt`) | Not installed in any organization project; real HTTPS call not yet made |
| First real gateway call (`scripts/gateway_smoke_test.py`) | Ready to run | Offline harness 17/17 against a fake Supabase server (`docs/evidence/gateway_smoke_harness.txt`) | Owner runs it after the first approved organization install |
| Staging | Tested (local) | `integration.raw_record`, 30-day retention (M4 49/49) | Not applied live (D23) |
| Synchronization | Tested (local) | Batches, checkpoints, logs, quarantine live (M3 84/84). Sync runner (M6, ADR 0008): SQL side 49/49, 17/17 breaks caught; runner code 37/37 end to end over HTTP against the real store gateways | Not deployed (D25); real Supabase Auth/PostgREST, Deno and pg_cron untested until then; retention of batches/logs (D20) |
| Warehouse | Tested (local) | Galaxy schema per System Documentation 18/20; loader, quarantine, reconciliation; M4 49/49, 19/19 breaks caught; real adapters end to end 19/19 (`docs/evidence/m4_warehouse_local_run.txt`, ADR 0006) | Not applied live (D23); reporting layer next |
| Reporting layer and OLAP | Tested (local) | 20.7 summaries, views and allow-listed `api.olap`; M5 51/51, 19/19 breaks caught; real adapters to dashboard numbers end to end 25/25 (ADR 0007) | Not applied live (D24, after D23) |
| Database functions | Tested | Permission allow-list checked live; every function pins search_path | Per-function reference is in the data dictionary |
| Audit logging | Tested | Append-only proven; admin actions audited (M1–M3) | none |
| Automated tests | Tested (local + live SQL) | `docs/evidence/m1_m2_m3_local_run.txt`, `m*_live_supabase.md` | GitHub Actions not yet run; Supabase CLI not used yet |

## Run the tests (disposable local PostgreSQL)
```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGPASSWORD=...   # a DISPOSABLE server, never a real project
bash scripts/run_local_tests.sh      # clean install of every migration + M1, M2, M3 tests
bash scripts/prove_failfast.sh       # a broken migration must fail the run
bash scripts/mutation_check_m2.sh    # 11 security breaks, each must be caught
bash scripts/mutation_check_m3.sh    # 10 sync-integrity breaks, each must be caught
python3 scripts/make_live_tests.py   # regenerate supabase/tests/live/*.sql after changing a test
(cd baseline && sha256sum -c SHA256SUMS --quiet)
```

## Real-token test (run on your own computer)
Uses the project URL and the **publishable** key only; refuses a secret/service-role key.
1. Supabase dashboard → Project Settings → Data API → Exposed schemas: add `api`, save.
2. `pip install bcrypt` then `export SUPABASE_URL=https://<ref>.supabase.co SUPABASE_PUBLISHABLE_KEY=<publishable key>`
3. `python3 scripts/real_token_test.py prepare` → paste the printed SQL file into the SQL Editor and run it.
4. `python3 scripts/real_token_test.py run` → writes `docs/evidence/real_token_<date>_<run>.md`.
5. `python3 scripts/real_token_test.py teardown` → paste that SQL file into the SQL Editor (deletes the 3 temporary accounts).

Requires TOTP MFA to be enabled in Authentication settings (it is on by default). While the temporary Super Admin exists,
`app.bootstrap_super_admin` refuses to run, so finish the teardown first.

## First Super Admin
Create your account (Authentication → Users → Add user; it starts inactive), then as the database owner:
`select app.bootstrap_super_admin('you@example.com');`. Admin actions require an MFA (aal2) session.

## Layout
`baseline/` reviewed files (never edit) · `supabase/migrations/` central DB only · `supabase/tests/` (local + `live/`) ·
`scripts/` · `docs/` (architecture, ADRs, data dictionary, evidence, open decisions, `source-inspection/` incl. ZPU) · `worker/` and `web/` placeholders.

## Rules
Never run source migration 010 outside staging with owner approval · never modify source databases · no secrets in the repo ·
no test claims without saved output · nothing marked Tested without an executed, passing test.
