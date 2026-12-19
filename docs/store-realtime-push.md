# Store changes on the website within seconds (real-time push)

Written 19 Dec 2026 after ZPU changed stock and OmniSpace did not seem to show it, and the owner asked for a push
with no delay.

## What was happening
1. **Changes arrived up to about an hour late.** A store's change reaches the website only through the hourly chain:
   the GitHub Actions loader pulls the store's gateway into `omnispace_wh`, then `central-sync` copies it into the
   central warehouse. GitHub drops many scheduled runs, so loads run about once an hour; the gateway also hands out
   only changes older than 60 seconds. On 19 Dec ZPU's changes took 9 to 50 minutes.
2. **105 of ZPU's 548 products never appeared.** BI Analytics and Organizations asked for the first 500 stock rows of
   all stores, sorted by name. ZPU's names all start with "Z", so the last 105 were cut off.
3. **Open pages never refreshed.** Every screen reads its data once, when it opens.

## What "no delay" means here
Nothing over the internet is instant. With this change, a saved change at the store should show on an open page in
about 1 to 3 seconds:

| Step | Typical time |
|---|---|
| Store's transaction commits; pg_net sends the request | well under 1 s |
| Central receiver checks the signature and loads the records (contract checks, summaries) | a few hundred ms |
| Realtime tells open pages; the page waits 0.5 s for more changes, then re-reads | about 1 s |

The hourly chain keeps running unchanged as the safety net and the full check (reconciliation of every day).

## How it works
```
store DB (041, deferred trigger at commit) --signed records--> central api.receive_store_push (migration 35)
                                                                  | open_batch(push) -> load_page -> finish_batch
                                                                  | reporting.refresh_changed()
                                                                  | realtime.send('omnispace:data')  (names only)
open pages (lib/live.js) <---------------- private Realtime channel, signed-in users only ----+  -> re-read api views
```
- **Store side** (ZPU's `041_omnispace_realtime_push.sql`, kept with ZPU's other OmniSpace scripts, not in this
  repository): statement triggers note which products, orders, returns and expenses a transaction touched; a deferred
  trigger builds the records from the store's own 020 views just before commit (so the final state, one request per
  transaction) and queues one HTTPS request with pg_net. Off until ZPU enables it; a failure never blocks ZPU's write.
- **Central side** (`supabase/migrations/20261212000035_store_realtime_push.sql`): `api.receive_store_push(payload,
  signature)`, callable only by anon (the store uses the central project's publishable key). It checks an HMAC-SHA256
  signature with the store's Vault secret `store_push_secret_<ORG>`, refuses anything more than 5 minutes old or
  ahead, refuses repeats, limits pushes per minute and records per push, then loads each entity through the same
  `integration.load_page` as every other load: contract validation, quarantine, newer-wins corrections, tombstones.
  A push never moves the scan watermark. If the hourly copy is loading the same entity at that moment, the records
  wait in `integration.store_push_inbox` and load with the next push.
- **Pages** (`lib/live.js`, `lib/liveCore.js`): Executive View, Dashboard, BI Analytics, Organizations and System
  Dashboard join the private channel `omnispace:data` and re-read when a store's push lands, without blanking the
  page. If the channel cannot be joined they re-read every 60 seconds while the tab is visible.
- **Stock list**: `apiSelect` now reads in pages of 1,000 (the Data API's silent per-request limit); both stock lists
  ask for up to 20,000 rows, so every product shows.

## Options considered
| Option | Time to an open page | Store-side work | Risk |
|---|---|---|---|
| A. Store pushes the changed records (chosen) | ~1-3 s | install 041, keep a secret | Reuses the contract checks; hourly chain still verifies |
| B. Store sends a "changed" ping, OmniSpace starts its normal load early | ~4-6 min | small trigger | Bound by GitHub Actions start-up and the gateway's 60 s margin |
| C. Run the hourly load every 10 minutes | ~10-25 min | none | GitHub drops scheduled runs |
| D. OmniSpace listens to the store's own Realtime feed | seconds | Realtime access for our sync user | Needs an always-on listener OmniSpace does not have; raw rows, not contract records |

## Data safety
- Signed, time-limited, single-use requests; per-store secret; the organization in the payload only picks the secret.
- Every record passes the same validation as the hourly load; bad records are quarantined, not loaded.
- Ordering: an older version arriving late never overwrites a newer one (newer-wins by `source_updated_at`).
- Lost requests (store or network down): the hourly chain loads them. Transactions over 1,000 records are left to
  the hourly chain too.
- Lines and the day's control total travel together, so the daily totals check stays matched.

## Switching it on (each step needs the owner's yes)
1. Merge this branch (redeploys the site: the full stock list and live refresh; the receiver accepts nothing yet).
2. Apply migration 35 to the central project and run `supabase/tests/live/m35_live.sql`.
3. Create the Vault secret `store_push_secret_ZPU` (40+ random characters) and
   `insert into integration.store_push (org_key, enabled) select org_key, true from org.organization where org_code = 'ZPU'`.
4. Send ZPU, privately: 041, the receiver address (`https://<central ref>.supabase.co/rest/v1/rpc/receive_store_push`),
   the publishable key and the secret. ZPU enables pg_net, runs 041 and sets `enabled = true`.
5. Watch one change end to end.

## Tests
- `supabase/tests/m35_store_push.sql`: 34 checks (who may call it, off by default, a full push to the stock list and
  daily totals, replay, clock window, altered payload, other store's secret, size and rate limits, newer wins,
  quarantine, waiting while the hourly copy runs, the change channel policy). `scripts/test_rollback.sh m35` proves
  the rollback.
- `node scripts/test_live_and_paging.mjs`: 24 checks (paging, the 605-row stock list, live refresh timing, polling
  fallback, hidden tabs).
- ZPU's package has an end-to-end test: ZPU's real schema with 010, 020 and 041 on one throwaway database, every
  migration here on another; each queued request is handed to the receiver as anon and checked on the website's
  views (37 checks).
