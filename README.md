# OmniSpace Operations Analytics Platform — backend-first

Central, read-only analytics platform over three independent organizations (PSG, KPOP, ZPU-pending).
Stack: Supabase (PostgreSQL, Auth, RLS) · Python ETL worker · Next.js on Vercel (later).

## Status
| Item | State |
|---|---|
| `baseline/` — reviewed contract v1.3 + adapters | Approved, **read-only** (checksummed). Contract 161/161, ProGear 92/92, KpopHAVEN 96/96, re-run on PostgreSQL 16 (`docs/evidence/baseline_rerun.txt`) |
| Milestone 1 migrations (7) | Written and **tested on a clean local PostgreSQL 16**: 47 checks pass, 7/7 deliberate breaks caught, a broken migration fails the run (`docs/evidence/`) |
| Applied to a Supabase project | **No.** The chosen project already contains a warehouse. See `docs/adr/0002-existing-supabase-project.md` |
| Real Supabase Auth / RLS with real tokens | Not tested (Milestone 2) |
| GitHub Actions workflow | Written, **not yet run** |
| Worker, warehouse, analytics, frontend | Not started |

## Run the tests
```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGPASSWORD=...   # a DISPOSABLE server
bash scripts/run_local_tests.sh      # drops/creates omnispace_central_test, applies migrations, runs audits + tests
bash scripts/prove_failfast.sh       # a broken migration must fail the run
(cd baseline && sha256sum -c SHA256SUMS --quiet)
python3 -I baseline/approved_baseline/contract_v1.3/test_contract_v1_3.py   # needs: pip install jsonschema
```

## Layout
`baseline/` reviewed files (never edit) · `supabase/migrations/` central DB only · `supabase/tests/` · `scripts/` · `docs/` (ADRs, data dictionary, evidence, open decisions) · `worker/` and `web/` placeholders.

## Rules
Never run source migration 010 outside staging with owner approval · never modify source databases · no secrets in the repo · no test claims without saved output.
