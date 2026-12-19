// Tests for lib/liveCore.js: open pages re-read when a store pushes a change.
// No database, no network, no installed packages: node scripts/test_live_refresh.mjs
import { createLiveRefresher, LIVE_TOPIC, LIVE_EVENT } from "../lib/liveCore.js";

let pass = 0;
let fail = 0;
function check(ok, what) {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${what}`);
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

console.log(`LIVE_REFRESH_RESULT ${pass}/${fail}`);
if (fail) process.exit(1);
