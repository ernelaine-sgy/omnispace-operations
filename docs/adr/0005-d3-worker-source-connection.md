# ADR 0005: D3, how OmniSpace connects to each organization's source

Status: **accepted** (2026-12-13). Decided by the owner's System Documentation v1.0, section 22.5: OmniSpace pulls
over HTTPS from each organization's own Supabase project, using that project's public (publishable) key plus a
dedicated read-only sync user whose password is kept in OmniSpace's Vault. This replaces the earlier proposal in this
ADR (a login role through the connection pooler), which is kept below as a rejected option.

Built and tested locally: the source-side gateway script `source_side/030_omnispace_sync_access.sql`.
Not built yet: the Edge Function that makes the calls (D4), and the Super Admin RPCs to configure a connection.
Nothing has been installed in any organization's project.

## Context
- Each organization (ProSportsGear, KpopHAVEN, later ZPU) has **its own Supabase project and its own Vercel hosting**,
  owned by its own team member. OmniSpace has no owner access to those projects.
- Each approved adapter (`baseline/approved_baseline/task2_*_v1.3/sql/020_omnispace_api_adapter.sql`) installs schema
  `omnispace_api` with `get_page(entity, updated_since, after_key, updated_until, limit)` and `meta()`, both
  `SECURITY DEFINER` with an empty `search_path`, plus a NOLOGIN role `omnispace_reader`. The adapter decides *what*
  can be read; D3 decides *how OmniSpace gets to call it*.
- Contract v1.3 is the data contract (it was preferred over System Documentation section 20.8; the requirements
  document for organization developers follows v1.3).

## Decision
1. **Transport:** the organization's Supabase Data API over HTTPS (`org.org_connection.transport = 'data_api'`,
   endpoint = the project URL).
2. **Identity:** a dedicated Supabase Auth user in each organization's project (for example
   `omnispace-sync@<org domain>`), with **no** staff, admin or customer record, so the store's own RLS gives it
   nothing. OmniSpace signs in with the publishable key + this user's email and password and gets a short-lived user
   token.
3. **Gateway:** the organization runs `source_side/030_omnispace_sync_access.sql` after the adapter. It creates schema
   `omnispace_sync` with:
   - `allowed_user`: the allow-list of sync user IDs (RLS on, no policies, no grants: unreachable over the API);
   - `meta()` and `get_page(entity, updated_since, after_key, updated_until, "limit")`: wrappers that refuse
     (`42501`, HTTP 403) unless `auth.uid()` is on the allow-list, then call the adapter unchanged.
   Only `omnispace_sync` is added to the Data API's exposed schemas. `omnispace_api` stays unexposed, and
   `omnispace_reader` keeps its grants (unused by this path, harmless).
4. **Secrets:** the sync password lives only in OmniSpace's Vault, referenced by `org.org_connection.vault_secret_id`.
   The organization's secret / service_role key and JWT secret are never requested or held. The publishable key is
   public by design.
5. **Runtime:** a pg_cron job every 5 minutes enqueues due organizations (default interval 60 minutes); an Edge Function
   does the sign-in and the paging (windows of at most 45 days, ending 1 minute before now), per the System
   Documentation. This is D4 and is not built yet.
6. **Revocation and rotation:** the organization deletes the allow-list row (or the user) to cut access at once.
   Rotation: the organization sets a new password, OmniSpace updates Vault, the next run uses it. Every connection
   change on the OmniSpace side is audited.

### Request shape
```
POST https://<project>.supabase.co/auth/v1/token?grant_type=password   (apikey: <publishable key>)
  {"email": "...", "password": "<from Vault>"}                           -> access_token

POST https://<project>.supabase.co/rest/v1/rpc/get_page
  apikey: <publishable key>; Authorization: Bearer <access_token>; Content-Profile: omnispace_sync
  {"entity":"order_lines","updated_since":"2026-12-01T00:00:00.000Z","after_key":null,
   "updated_until":"2026-12-12T23:59:00.000Z","limit":500}
```

## Evidence (local, executed)
`source_side/tests/run_sync_access_tests.sh` builds each store's database from a copy of the approved baseline, runs the
baseline adapter tests (KpopHAVEN 96/96, ProGear 92/92), applies 030 twice, and runs 43 checks per store, simulating
Data API requests (`SET ROLE` + `request.jwt.claims`, with `auth.uid()` defined exactly as Supabase defines it):
- the sync user gets results identical to the adapter (meta, order_lines with named arguments, products, default
  limit, cursor continuation, adapter errors passed through);
- the sync user cannot call `omnispace_api` directly, read its tables, read or change the allow-list, read the store's
  orders/sales/customers/returns (0 rows under the store's RLS), or call KpopHAVEN's `create_order`;
- fixture checks first assert, as the owner, that each of those tables has rows, so an empty dataset cannot produce a
  false pass; the runner then empties a table and confirms the fixture checks fail;
- on ProSportsGear, the sync user can read the nine public catalog tables (pre-existing policy), exactly as anon can;
- other signed-in users, tokens with no or a forged `sub`, and anon are all refused;
- removing the allow-list row revokes at once; deleting the auth user removes its row;
- 030 refuses to run if the adapter is missing.
`source_side/tests/mutation_check_sync_access.sh`: 11 deliberate weakenings of 030 are each caught by the tests.
Evidence file: `docs/evidence/sync_access_local_run.txt`.

**Not yet verified:** a real HTTPS call through a real Supabase Data API. This sandbox cannot reach `*.supabase.co`.
The first organization install must be followed by one real `meta()` and one real `get_page` call, recorded as evidence.

## Consequences and accepted risks
- **No IP pinning.** Supabase Network Restrictions do not cover the HTTPS APIs. Compensations: the allow-list, a long
  random password held only in Vault, read-only wrappers, and immediate revocation by the organization.
- **The gateway controls the adapter, not the whole project.** The sync user is an ordinary authenticated user, so it
  can also read, through the organization's own public API, whatever that organization's existing policies already give
  every signed-in user (or anon). It never sees *less* than other signed-in users. Checked for the two approved stores:
  - **ProSportsGear:** its policies let anon *and* authenticated read nine catalog tables (`products`,
    `product_variants`, `brands`, `departments`, `activities`, `activity_classifications`,
    `activity_classification_map`, `product_activities`, `product_audiences`). The sync user can read these directly,
    without the gateway. This is pre-existing public data, not opened by 030; the tests record it and check the sync
    user sees exactly what anon sees there, no more. It sees 0 sales, sale items, customers and returns.
  - **KpopHAVEN:** every table is gated on a staff/admin profile, so the sync user sees 0 rows in orders, order items,
    customers, products and inventory, and cannot call `create_order`.
  Each organization must confirm the sync user has no staff, admin or customer record (acceptance check in the
  requirements document).
- **Auth rate limits** on password sign-in apply. One sign-in per run is far below them; the Edge Function must reuse
  the token for the whole run.
- **Organizations must expose one extra schema** (`omnispace_sync`), which can be undone with
  `drop schema omnispace_sync cascade`.

## Options considered
- **A. Login role through the connection pooler** (the earlier recommendation). Rejected: it needs a database password
  per organization and a long-running worker with a fixed IP, and the System Documentation chose HTTPS + Edge Function.
  Its one advantage (IP restriction) does not outweigh that on the Free plan.
- **B. Data API with a JWT minted for `omnispace_reader`.** Rejected: minting needs the project's JWT secret, which can
  mint `service_role` tokens; far too powerful a credential to hold.
- **C. An Edge Function proxy inside each organization.** Rejected: new code to build and run in every organization's
  project, for no gain over the gateway schema.
- **D. Organizations push to OmniSpace.** Rejected: reverses ownership and changes the stores' operational systems.

## What happens next
1. Organizations install 010, 020 and 030 and create the sync user (requirements document, setup checklist).
2. OmniSpace builds: Super Admin RPCs to set a connection's endpoint and Vault secret (audited, MFA-gated), a
   connection test that calls `meta()` and stores the result in `org.org_capability`, and the Edge Function (D4).
3. First real call per organization recorded as evidence before any connection is enabled, with
   `scripts/gateway_smoke_test.py`, run on the owner's computer (this workspace cannot reach `*.supabase.co`). It uses
   only the organization's URL, publishable key and sync account (password typed at a hidden prompt), refuses secret
   keys, and writes `docs/evidence/gateway_<org>_<timestamp>.md`. Its logic is tested offline against a fake Supabase
   server by `scripts/test_gateway_smoke.py` (a correct install passes; 7 broken installs are each caught).
