// Tests for lib/paging.js (reading past the Data API's 1,000-row page) and lib/liveCore.js (open pages re-read when a
// store pushes a change). No database, no network, no installed packages: node scripts/test_live_and_paging.mjs
import { readAllPages, orderKeys } from "../lib/paging.js";
import { createLiveRefresher, LIVE_TOPIC, LIVE_EVENT } from "../lib/liveCore.js";

let pass = 0;
let fail = 0;
function check(ok, what) {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${what}`);
}

// ------------------------------------------------------------------ paging
function fakeTable(n) {
  const rows = Array.from({ length: n }, (_, i) => ({ i }));
  const requests = [];
  const fetchPage = async (from, to) => {
    requests.push([from, to]);
    return rows.slice(from, Math.min(to + 1, 1000 + from)); // the server never returns more than 1,000
  };
  return { rows, requests, fetchPage };
}

{
  const t = fakeTable(2500);
  const got = await readAllPages(t.fetchPage, 20000);
  check(got.length === 2500 && got[2499].i === 2499, "2,500 rows with limit 20,000: every row comes back");
  check(JSON.stringify(t.requests) === "[[0,999],[1000,1999],[2000,2999]]", "read in pages of 1,000 (0-999, 1000-1999, 2000-2999)");
}
{
  const t = fakeTable(2500);
  const got = await readAllPages(t.fetchPage, 500);
  check(got.length === 500 && t.requests.length === 1 && t.requests[0][1] === 499, "limit 500: one request for rows 0-499");
}
{
  const t = fakeTable(1500);
  const got = await readAllPages(t.fetchPage, 1200);
  check(got.length === 1200 && JSON.stringify(t.requests) === "[[0,999],[1000,1199]]", "limit 1,200: the second page asks only for the 200 still needed");
}
{
  const t = fakeTable(2000);
  const got = await readAllPages(t.fetchPage, 0);
  check(got.length === 2000 && t.requests.length === 3, "limit 0 means every row (as before); an empty last page ends the read");
}
{
  const t = fakeTable(0);
  const got = await readAllPages(t.fetchPage, 1000);
  check(got.length === 0 && t.requests.length === 1, "an empty view gives [] after one request");
}
{
  let threw = false;
  try {
    await readAllPages(async () => {
      throw new Error("permission denied");
    }, 10);
  } catch (e) {
    threw = e.message === "permission denied";
  }
  check(threw, "an error from the Data API is passed on, not swallowed");
}
check(JSON.stringify(orderKeys("a")) === '["a"]' && JSON.stringify(orderKeys(["a", "b"])) === '["a","b"]' && orderKeys(null).length === 0,
  "order keys: a name or a list of names");

// The ZPU stock list as it stood on 19 Dec 2026: 29 PSG + 28 KPOP + 548 ZPU rows, sorted by product name. ZPU's
// product names all start with "Z", so they sort last.
{
  const inv = [
    ...Array.from({ length: 29 }, (_, i) => ({ org_code: "PSG", product_name: `M product ${String(i).padStart(3, "0")}` })),
    ...Array.from({ length: 28 }, (_, i) => ({ org_code: "KPOP", product_name: `B album ${String(i).padStart(3, "0")}` })),
    ...Array.from({ length: 548 }, (_, i) => ({ org_code: "ZPU", product_name: `Z part ${String(i).padStart(3, "0")}` })),
  ].sort((a, b) => a.product_name.localeCompare(b.product_name));
  const server = async (from, to) => inv.slice(from, Math.min(to + 1, from + 1000));
  const before = await readAllPages(server, 500);
  const after = await readAllPages(server, 20000);
  const zpu = (rows) => rows.filter((r) => r.org_code === "ZPU").length;
  check(zpu(before) === 443, "old request (limit 500) showed only 443 of ZPU's 548 products (the bug)");
  check(zpu(after) === 548 && after.length === 605, "new request (limit 20,000) shows all 548 ZPU products and all 605 rows");
}

// ------------------------------------------------------------------ live refresh
function fakeClock() {
  let now = 0;
  let id = 0;
  const timers = new Map();
  return {
    setTimer(fn, ms) { id += 1; timers.set(id, { at: now + ms, fn }); return id; },
    clearTimer(t) { timers.delete(t); },
    advance(ms) {
      const end = now + ms;
      for (;;) {
        let next = null;
        for (const [k, t] of timers) if (t.at <= end && (!next || t.at < next[1].at)) next = [k, t];
        if (!next) break;
        timers.delete(next[0]);
        now = next[1].at;
        next[1].fn();
      }
      now = end;
    },
    pending: () => timers.size,
  };
}
function fakeChannel() {
  const ch = { onMessage: null, onStatus: null, closed: false };
  ch.subscribe = (onMessage, onStatus) => { ch.onMessage = onMessage; ch.onStatus = onStatus; return () => { ch.closed = true; }; };
  return ch;
}
function refresher(opts = {}) {
  const clock = fakeClock();
  const ch = fakeChannel();
  let ticks = 0;
  let visible = true;
  const r = createLiveRefresher({ subscribe: ch.subscribe, onTick: () => { ticks += 1; }, isVisible: () => visible,
    setTimer: clock.setTimer, clearTimer: clock.clearTimer, ...opts });
  return { r, clock, ch, ticks: () => ticks, setVisible: (v) => { visible = v; } };
}
{
  const t = refresher();
  t.ch.onStatus("SUBSCRIBED");
  t.ch.onMessage({ org: "ZPU", entities: ["inventory_snapshots"] });
  check(t.ticks() === 0, "a broadcast does not re-read at once (waits for more changes)");
  t.clock.advance(499);
  check(t.ticks() === 0, "not before half a second");
  t.clock.advance(1);
  check(t.ticks() === 1 && t.r.mode === "live", "half a second after a broadcast the page re-reads once");
  for (let i = 0; i < 4; i += 1) { t.ch.onMessage({}); t.clock.advance(100); }
  t.clock.advance(500);
  check(t.ticks() === 2, "four broadcasts within half a second lead to one re-read");
  t.clock.advance(600000);
  check(t.ticks() === 2, "while the channel is joined, nothing polls (no needless reads)");
}
{
  const t = refresher();
  t.clock.advance(10000);
  check(t.r.mode === "polling", "channel not joined within 10 seconds: falls back to polling");
  t.clock.advance(60000);
  check(t.ticks() === 1, "polling re-reads every 60 seconds");
  t.ch.onStatus("SUBSCRIBED");
  t.clock.advance(180000);
  check(t.ticks() === 1 && t.r.mode === "live", "once the channel joins, polling stops");
  t.ch.onStatus("CHANNEL_ERROR");
  t.clock.advance(60000);
  check(t.ticks() === 2 && t.r.mode === "polling", "a channel error starts polling again");
}
{
  const t = refresher();
  t.ch.onStatus("SUBSCRIBED");
  t.setVisible(false);
  t.ch.onMessage({});
  t.clock.advance(5000);
  check(t.ticks() === 0, "a hidden tab does not re-read");
  t.setVisible(true);
  t.r.visible();
  check(t.ticks() === 1, "when the tab is shown again it catches up once");
  t.r.visible();
  check(t.ticks() === 1, "and only once");
}
{
  const t = refresher();
  t.ch.onStatus("SUBSCRIBED");
  t.ch.onMessage({});
  t.r.stop();
  t.clock.advance(120000);
  check(t.ticks() === 0 && t.ch.closed && t.clock.pending() === 0, "leaving the page stops everything and closes the channel");
}
check(LIVE_TOPIC === "omnispace:data" && LIVE_EVENT === "data_changed", "listens on omnispace:data for data_changed (what migration 35 sends)");

console.log(`LIVE_AND_PAGING_RESULT ${pass}/${fail}`);
if (fail) process.exit(1);
