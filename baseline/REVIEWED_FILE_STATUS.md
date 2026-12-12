# OmniSpace backend foundation — reviewed file set

## Canonical baseline included
- Contract v1.3 JSON Schema and its matching 161-check test suite/output.
- ProGear adapter v1.3 SQL, sample seed, test code, sample response, output and mutation output.
- KpopHAVEN adapter v1.3 SQL, sample seed, test code, sample response, output and mutation output.
- ProGear and KpopHAVEN source SQL/migration references needed to rebuild the sample test databases.
- Original OmniSpace system documentation v1.0 as a requirements reference.

## Review performed
- Executed the contract v1.3 Python test suite in this environment: 161/161 passed.
- Inspected the ProGear v1.3 adapter test output: 92/92 reported passed.
- Inspected the KpopHAVEN v1.3 adapter test output: 96/96 reported passed.
- Inspected the adapter SQL, rebuild scripts, mapping documents, system documentation and supplied source SQL archives.
- No PostgreSQL server/psql is available in this review runtime, so the ProGear/KpopHAVEN SQL rebuilds were not independently rerun here. Their reported adapter results are not independent execution by this reviewer.

## Important corrections and limitations
1. The original v1.0 system documentation contains earlier assumptions that conflict with contract v1.3 (notably cost required on every line). Contract v1.3 and later approved decisions supersede those statements.
2. The older uploaded ProGear and KpopHAVEN mapping DOCX files refer to v1.1/v1.2 and do not reflect all v1.3 changes. They are intentionally excluded from the approved baseline; refresh them before treating them as current.
3. The supplied `run_all.sh` files used pipelines ending in `|| true`, which can hide SQL migration failures. The copies in this bundle have been changed to fail fast. These corrected scripts have not been run here because PostgreSQL/psql is unavailable.
4. The ProGear and KpopHAVEN tests use constructed sample data and Supabase auth stubs. They do not certify real source database integration, production migration safety, real Supabase Auth or RLS.
5. Migration 010 remains staging-only. No production application is authorized.
6. ZPU source SQL is not an approved adapter. It is not included in the approved baseline. Inspect and map it separately before implementation.
7. The system documentation defines `fact_returns` at returned-line grain but gives an older uniqueness rule at return-header grain. Resolve this mismatch before creating the return fact table.
8. ProGear still needs a `sale_items.subtotal` arithmetic cross-check, delete privilege/history safeguards and realistic query-volume benchmarks.
9. Cost for ProGear is an estimated standard cost, not a verified cost-at-sale. KpopHAVEN has no tracked cost. Financial reports must expose coverage and limitations.

## Files deliberately not marked approved
- Earlier contract v1.1 and v1.2 schemas/tests.
- Earlier ProGear and KpopHAVEN adapter ZIPs.
- Older mapping DOCX files (stale version references).
- ZPU source SQL pending source inspection and adapter mapping.
- Any live database migrations or credentials.

## Rebuild script note
The two `run_all.sh` files in this bundle have been edited only to remove error-masking `grep ... || true` pipelines. Run them only in disposable local test databases: both scripts drop and recreate their named test databases. Never point them at production.
