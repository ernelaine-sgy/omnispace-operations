# Scripts that run in an organization's Supabase project

These are given to each organization's developer. OmniSpace never runs them itself and never holds owner access to an
organization's project. See ADR 0005 for why the connection works this way.

Order of installation, in the organization's SQL editor:
1. `010_<org>_change_tracking.sql`: from `baseline/approved_baseline/task2_<org>_v1.3/sql/` (adds last-updated times).
2. `020_omnispace_api_adapter.sql`: same folder (the read-only adapter in schema `omnispace_api`).
3. `030_omnispace_sync_access.sql`: this folder (the gateway in schema `omnispace_sync`; the header lists the
   follow-up steps: create the sync user, add it to the allow-list, expose `omnispace_sync`).

`030` is the same for every organization. It controls access to the adapter only: the sync user can still read
whatever the organization's own policies give every signed-in user (for ProSportsGear, nine public catalog tables).
 Undo: `drop schema omnispace_sync cascade;` and un-expose the schema.

Tests (local Postgres, never a real project):
- `tests/run_sync_access_tests.sh <socket_dir> <port>`: builds both stores from a copy of the baseline and runs the checks.
- `tests/mutation_check_sync_access.sh <socket_dir> <port>`: proves the checks catch 11 deliberate weakenings.
