# Gateway installation guide (for each organization's developer)

**Status:** prepared only. No organization has installed anything. Each install needs the project owner's go-ahead,
plus agreement from that organization.

**What the gateway is:**
- A read-only door in **the organization's own** Supabase project.
- OmniSpace never gets the organization's secret key, its database password or owner access.
- It signs in as one dedicated user and can call exactly two functions: `omnispace_sync.meta()` and
  `omnispace_sync.get_page(...)`. Design: ADR 0005.

**Time needed:** about 20 minutes in the Supabase dashboard. No downtime. The organization's app is not changed.

## Common steps (both organizations)

Run everything in **that organization's** project (Supabase dashboard → SQL Editor). OmniSpace runs none of it.

| # | Step | Check that it worked |
|---|---|---|
| 1 | Run the organization's `010_<org>_change_tracking.sql` (file named below). It adds `updated_at` columns where missing and triggers that keep them current. It is additive and reversible (the file ends with its manual rollback). | `select count(*) from information_schema.triggers where trigger_name = 'trg_omnispace_updated_at';` is greater than 0 |
| 2 | Run `020_omnispace_api_adapter.sql` from the same folder. It creates the read-only adapter in schema `omnispace_api`. | `select omnispace_api.meta();` returns `contract_version` `1.3` and the organization code below |
| 3 | Run `source_side/030_omnispace_sync_access.sql`. It creates the gateway in schema `omnispace_sync`. It is safe to run twice. | `select count(*) from omnispace_sync.allowed_user;` returns 0 |
| 4 | Authentication → Users → **Add user**. E-mail, e.g. `omnispace-sync@<org-domain>`. Password: **at least 16 random characters**. Turn **Auto Confirm User** on. Give this user **no** staff, admin or customer record. | The user is listed as confirmed |
| 5 | Allow the user (replace the e-mail): `insert into omnispace_sync.allowed_user (user_id, note) select id, 'OmniSpace sync user' from auth.users where email = 'omnispace-sync@<org-domain>';` | `select count(*) from omnispace_sync.allowed_user;` returns 1 |
| 6 | Project Settings → Data API → **Exposed schemas**: add `omnispace_sync`. Do **not** add `omnispace_api`. | Only `omnispace_sync` is new in the list |
| 7 | Send OmniSpace, through the agreed secure channel (not chat, e-mail or the repository): the project URL, the **publishable** key (`sb_publishable_…`), the sync e-mail, and the password. Never send the secret / `service_role` key. OmniSpace will refuse it anyway. | — |

After step 7 the project owner runs the smoke test from their own computer. It is the first real HTTPS call:

```bash
export ORG_PUBLISHABLE_KEY=sb_publishable_...
python3 scripts/gateway_smoke_test.py --org psg|kpop --url https://<ref>.supabase.co --email omnispace-sync@<org-domain>
```

- The password is typed at a hidden prompt and is never saved.
- The test writes `docs/evidence/gateway_<org>_<timestamp>.md`.
- It must exit 0: meta and two pages are readable, and every private table returns **0 rows** to the sync user.
- Only then is the connection entered in OmniSpace (Data Integration → Configure, which needs MFA).

**Revoke access** (the organization can do this at any time without asking OmniSpace):
`delete from omnispace_sync.allowed_user;` or delete the sync user.
**Remove everything:** `drop schema omnispace_sync cascade;` then un-expose it. 010 and 020 can stay; they are harmless.

## ProSportsGear PH (PSG)

| Item | Value |
|---|---|
| Files | `baseline/approved_baseline/task2_progear_v1.3/sql/010_progear_change_tracking.sql`, `…/020_omnispace_api_adapter.sql`, `source_side/030_omnispace_sync_access.sql` |
| `meta()` organization code | `PSG`. **Provisional (D21):** confirm it before the first install, because it is checked on every run (`ORG_CODE_MISMATCH`) |
| Smoke test | `--org psg` |
| Pre-existing exposure (not caused by the gateway) | PSG's own policies let anon and signed-in users read 9 catalog tables (products, product_variants, brands, departments, activities, activity_classifications, activity_classification_map, product_activities, product_audiences). The sync user can read them like any signed-in user. The smoke test lists them and checks that the private tables are 0 |
| What to expect on the first sync | About 855 order lines in the baseline data; **81 lines and 1 control total are quarantined** in the baseline data because they carry placeholder dates (2000-01-02/03), before the warehouse calendar's start (2024-01-01). Separately, PSG's adapter **withholds 19 Completed lines** (`DISCOUNT_ALLOCATION_REFUSED`: their discount cannot be allocated to lines) but still counts them in its daily control totals. So **10 of 38 days show a reconciliation difference**, all fully explained by those 19 lines (M4/M5/M6 evidence). The Data Integration card shows "28 of 38 days match · 10 differ". The withheld lines are a source-data issue for PSG to fix, not a sync error. Cost is recorded, so gross profit and margin are tracked |

## KpopHAVEN PH (KPOP)

| Item | Value |
|---|---|
| Files | `baseline/approved_baseline/task2_kpop_v1.3/sql/010_kpop_change_tracking.sql`, `…/020_omnispace_api_adapter.sql`, `source_side/030_omnispace_sync_access.sql` |
| `meta()` organization code | `KPOP` |
| Smoke test | `--org kpop` |
| What to expect on the first sync | About 1,039 rows, no quarantine in the baseline data. **No unit cost:** gross profit and margin show "Not tracked" and cost coverage 0% (amendment A1), never ₱0. **No channel:** sales appear as "Unmapped" (amendment A3), never guessed |

## ZPU Computers PH

Not ready. There is no adapter: its source questions (D9, `docs/source-inspection/zpu.md`) must be answered first.
The Data Integration screen shows ZPU as "Not connected (pending)" and offers no actions.
