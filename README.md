# OmniSpace Operations Analytics Platform — backend-first

Central, read-only analytics platform over three independent organizations (PSG, KPOP, ZPU-pending).
Stack: Supabase (PostgreSQL, Auth, RLS) · Python ETL worker · Next.js on Vercel (later).

## Status
| Item | State |
|---|---|
| `baseline/` — reviewed contract v1.3 + adapters | Approved, **read-only** (checksummed). Contract 161/161, ProGear 92/92, KpopHAVEN 96/96, re-run on PostgreSQL 16 (`docs/evidence/baseline_rerun.txt`) |
| Milestone 1 migrations (7) | Written and **tested on a clean local PostgreSQL 16**: 47 checks pass, 7/7 deliberate breaks caught, a broken migration fails the run (`docs/evidence/`) |
| Applied to Supabase | **Yes** — project `icoygxjegprsfnilrolq`, after the owner approved resetting its old prototype. 46/46 acceptance checks pass live; advisors show only INFO (see `docs/evidence/m1_live_supabase.md`, ADR 0002) |
| Milestone 2 migrations (6): profiles, roles, activation, RLS, API surface, bootstrap | Applied to the same project. Local clean install: 71 checks pass, 10/10 deliberate security breaks caught. Live: 71/71 pass, rolled back; advisors show no security findings (`docs/evidence/m2_live_supabase.md`, ADR 0003) |
| Real Supabase sign-in tokens, TOTP/aal2, Data API calls | **Not tested** — live tests impersonate users with SQL roles and claims |
| GitHub Actions workflow | Written, **not yet run** |
| Worker, warehouse, analytics, frontend | Not started |

## Run the tests
```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGPASSWORD=...   # a DISPOSABLE server
bash scripts/run_local_tests.sh      # drops/creates omnispace_central_test, applies migrations, runs audits + tests
bash scripts/prove_failfast.sh       # a broken migration must fail the run
bash scripts/mutation_check_m2.sh    # 10 deliberate security breaks, each must be caught (needs the test DB from run_local_tests.sh)
(cd baseline && sha256sum -c SHA256SUMS --quiet)
python3 -I baseline/approved_baseline/contract_v1.3/test_contract_v1_3.py   # needs: pip install jsonschema
```

## First Super Admin
Sign up through Supabase Auth first (the account starts inactive), then run as the database owner, not through the API:
`select app.bootstrap_super_admin('you@example.com');`
Admin RPCs require an MFA (aal2) session by default; enrol TOTP first.

## Layout
`baseline/` reviewed files (never edit) · `supabase/migrations/` central DB only · `supabase/tests/` · `scripts/` · `docs/` (ADRs, data dictionary, evidence, open decisions) · `worker/` and `web/` placeholders.

## Rules
Never run source migration 010 outside staging with owner approval · never modify source databases · no secrets in the repo · no test claims without saved output.
