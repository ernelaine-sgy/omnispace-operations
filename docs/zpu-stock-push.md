# ZPU stock changes: why they looked missing, and an early push

Written 19 Dec 2026 after ZPU changed stock and OmniSpace did not seem to show it.

## What was happening

1. **The data was arriving, about an hour late at most.** ZPU's stock changes on 19 Dec (Manila) reached the loader's
   warehouse 6 to 50 minutes after each change, and the central warehouse about 3 minutes after that. The delay is
   the schedule: `warehouse-sync` is set to run twice an hour, but GitHub drops many scheduled runs, so in practice
   it runs about once an hour. ZPU's gateway also only hands out changes older than 60 seconds.
2. **105 of ZPU's 548 products never appeared on screen.** BI Analytics and Organizations asked for the first 500
   rows of `api.v_inventory_current` sorted by product name, for all stores together (605 rows). ZPU's product names
   all start with "Z", so the last 105 ZPU products (ZYMBORA A520M Plus onward, including the ZYNTARA NVMe SSDs that
   changed that day) were cut off, however fresh the data was.

## What this change does

### Every stock row shows
`apiSelect` now reads in pages of 1,000 (the Data API's limit per request, which it applies silently) until it has
the rows asked for. Both screens ask for up to 20,000 stock rows with a stable order (name, store, product key).
Other screens that already asked for 2,000 or 5,000 rows now really get them.

### Early load when ZPU's data changes (off until switched on)

```
ZPU database --(1) "ZPU changed", signed--> OmniSpace /api/sync-hook --(2) start warehouse-sync--> GitHub Actions
     ^                                                                                                  |
     +-----------(3) loader reads the changes through ZPU's gateway, as today---------------------------+
                                                                   (4) central-sync copies them to the website
```

1. `source_side/zpu/040_omnispace_change_ping.sql` (installed by ZPU) adds statement triggers on products, product
   costs, orders, order items, returns and expenses. After a change commits, Supabase's pg_net sends
   `{"org":"ZPU","sent_at":"..."}` with header `x-omnispace-signature: t=<unix>,v1=<HMAC-SHA256 of "<t>.<body>">`.
   At most one ping every 30 seconds; a failure never blocks ZPU's own write. It carries no business data.
2. `app/api/sync-hook` checks the signature with ZPU's secret, refuses pings more than five minutes old or ahead,
   and starts `warehouse-sync` through GitHub's API, unless a run is already waiting to start (that run will read
   the change anyway).
3. The dispatched run waits 90 seconds (`settle_s`) so the change is older than the gateway's 60-second margin, then
   loads as usual. `central-sync` follows automatically.

Expected time from a ZPU change to the website: about 4 to 6 minutes, against up to about 75 minutes now. The
twice-hourly schedule stays as the safety net.

Edge case: GitHub keeps one waiting run per concurrency group (`warehouse-sync`, shared with `central-sync`). If a
ping arrives while a load is running and its copy step then queues, GitHub can cancel the waiting load; that change
then arrives with the next scheduled run.

### Options considered
| Option | Time to website | Needs from ZPU | Notes |
|---|---|---|---|
| A. Ping + early load (chosen) | ~4-6 min | install 040, store a secret | Reuses the tested loader and gateway; the ping is not trusted for data |
| B. Run the schedule every 10 minutes | ~10-25 min (GitHub drops runs) | nothing | One-line change; can be combined with A |
| C. ZPU posts stock rows to OmniSpace | ~1 min | a new API on both sides | Duplicates the loader, bypasses the gateway checks and reconciliation |
| D. Listen to ZPU's realtime feed | seconds | realtime access for our sync user | Needs an always-on listener, which OmniSpace does not have |

## Switching it on (each step needs the owner's yes)
1. Merge this branch (Vercel redeploys the site; the hook stays off).
2. In Vercel, add `OMNISPACE_SYNC_HOOK_SECRET_ZPU` (a new random secret, 40+ characters),
   `OMNISPACE_GITHUB_DISPATCH_TOKEN` (fine-grained token for this repository only, "Actions: read and write"), then
   `OMNISPACE_SYNC_HOOK_ENABLED=true`, and redeploy.
3. Send ZPU the endpoint address and the secret privately; ZPU enables pg_net, runs 040 and sets
   `endpoint_url`, `secret`, `enabled = true` in `omnispace_api.change_ping_config`.
4. Watch one change end to end (Actions shows a `warehouse-sync` run started by the API).

## Tests
- `node scripts/test_sync_hook.mjs`: 52 checks (signature, clock window, replay, other stores, waiting runs,
  dispatch shape, paging, the 605-row stock list).
- `bash source_side/zpu/tests/run_change_ping_tests.sh <host> <port>`: 29 checks on a throwaway database with a
  pg_net stand-in, including a ping built by the database and accepted by the endpoint code, and rollback.
