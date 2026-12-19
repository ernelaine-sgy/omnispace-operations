// Executive View logic: plain functions with no React or Supabase import, so node tests can load them
// (scripts/test_executive_view.mjs). The screen (components/ExecutiveScreen.js) only loads rows and draws.
//
// Design goals: one calm overview. Few numbers, each with a plain sentence; every store gets one health word;
// anything that needs attention says why in one line; details are one click away.

import { addDays } from "./olap.js";
import { summarizeDailyKpis } from "./kpiMath.js";

// Warehouse freshness rule (plan, idea 3): the sync runs about every 2 hours.
export const FRESH_HOURS = 3;
export const STALE_HOURS = 6;
// A store whose newest sales day is older than this many days before today needs a look.
export const DATA_LAG_DAYS = 2;

export const EXEC_RANGES = [
  { key: "7d", label: "7 days", days: 7 },
  { key: "30d", label: "30 days", days: 30 },
  { key: "90d", label: "90 days", days: 90 },
];

// Current period [from, to] and the period of the same length right before it.
// The period ends on the latest complete day (yesterday, Manila), as the specification asks, so a half-finished
// today never looks like a drop.
export function execBounds(rangeKey, today) {
  const r = EXEC_RANGES.find((x) => x.key === rangeKey) || EXEC_RANGES[1];
  const to = addDays(today, -1);
  const from = addDays(to, -(r.days - 1));
  return {
    key: r.key,
    days: r.days,
    from,
    to,
    prevFrom: addDays(from, -r.days),
    prevTo: addDays(from, -1),
  };
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
// "29 Nov" (this year) or "15 Dec 2023": dates in sentences, never raw ISO.
export function shortDay(iso, thisYear = new Date().getFullYear()) {
  if (!iso) return "";
  const [y, m, d] = String(iso).slice(0, 10).split("-").map(Number);
  return `${d} ${MONTHS[m - 1]}${y !== thisYear ? ` ${y}` : ""}`;
}

export function hoursSince(iso, now = new Date()) {
  if (!iso) return null;
  const t = new Date(iso).getTime();
  if (Number.isNaN(t)) return null;
  return Math.max(0, (now.getTime() - t) / 3600000);
}

export function agoLabel(iso, now = new Date()) {
  const h = hoursSince(iso, now);
  if (h == null) return "never";
  const min = Math.round(h * 60);
  if (min < 1) return "just now";
  if (min < 60) return `${min} min ago`;
  if (h < 48) return `${Math.round(h)} h ago`;
  return `${Math.round(h / 24)} days ago`;
}

const latest = (values) =>
  values.filter(Boolean).reduce((best, v) => (!best || String(v) > String(best) ? v : best), null);

// Warehouse freshness from the newest successful sync of any store.
export function warehouseFreshness(lastSuccessAt, now = new Date()) {
  const h = hoursSince(lastSuccessAt, now);
  const at = lastSuccessAt || null;
  if (h == null) return { state: "unknown", label: "No successful sync yet", hours: null, at };
  if (h < FRESH_HOURS) return { state: "fresh", label: "Up to date", hours: h, at };
  if (h <= STALE_HOURS) return { state: "aging", label: "A little behind", hours: h, at };
  return { state: "stale", label: "Out of date", hours: h, at };
}

const BAD_BATCH = new Set(["failed", "error"]);

// One health word per store, with plain reasons. `details` are what the expanded row shows.
// Inputs not visible to the signed-in role arrive as null and are simply skipped (never shown as zero).
export function storeHealth({
  org,
  connection = null,
  checkpoints = [],
  batches = null,
  openHeld = null,
  mismatches = null,
  lastDataDay = null,
  today,
  now = new Date(),
}) {
  const reasons = [];
  const lastSuccessAt =
    latest([connection?.last_success_at, ...checkpoints.map((c) => c.last_success_at)]) || null;
  const pending = org.registry_status === "pending" || org.is_active === false;
  const neverSynced = !lastSuccessAt;

  if (pending || neverSynced) {
    return {
      org_code: org.org_code,
      org_name: org.org_name || org.org_code,
      state: "not_live",
      label: "Not live yet",
      reasons: [pending ? "Waiting for approval before it can connect." : "Connected, but no data has arrived yet."],
      lastSuccessAt,
      lastDataDay,
      details: { connection, openHeld, mismatches, latestBatches: [] },
    };
  }

  const h = hoursSince(lastSuccessAt, now);
  if (h != null && h > STALE_HOURS) reasons.push(`Last good sync was ${agoLabel(lastSuccessAt, now)}.`);
  if (connection && connection.is_enabled === false) reasons.push("Its connection is switched off.");
  if (connection && ["failed", "error"].includes(connection.last_check_result)) {
    reasons.push("The last connection check failed.");
  }

  // Latest batch per entity: a failed one means some data did not arrive.
  const latestBatches = [];
  if (Array.isArray(batches)) {
    const byEntity = new Map();
    for (const b of batches) {
      if (b.org_code !== org.org_code) continue;
      const key = b.entity;
      const prev = byEntity.get(key);
      const at = b.finished_at || b.started_at || b.queued_at || "";
      if (!prev || String(at) > String(prev._at)) byEntity.set(key, { ...b, _at: at });
    }
    latestBatches.push(...byEntity.values());
    const failed = latestBatches.filter((b) => BAD_BATCH.has(b.status));
    if (failed.length) reasons.push(`The last ${failed.map((b) => b.entity.replace(/_/g, " ")).join(", ")} sync failed.`);
  }

  if (openHeld != null && openHeld > 0) {
    reasons.push(`${openHeld.toLocaleString("en-PH")} record${openHeld === 1 ? " is" : "s are"} held for review.`);
  }
  if (mismatches != null && mismatches.count > 0) {
    reasons.push(
      `${mismatches.count} day${mismatches.count === 1 ? "'s" : "s'"} totals don't match the store` +
        (mismatches.oldest ? ` (from ${shortDay(mismatches.oldest)}).` : "."),
    );
  }
  if (lastDataDay && today && lastDataDay < addDays(today, -DATA_LAG_DAYS)) {
    reasons.push(`No sales data after ${shortDay(lastDataDay)}.`);
  }

  return {
    org_code: org.org_code,
    org_name: org.org_name || org.org_code,
    state: reasons.length ? "attention" : "healthy",
    label: reasons.length ? "Needs attention" : "Healthy",
    reasons,
    lastSuccessAt,
    lastDataDay,
    details: { connection, openHeld, mismatches, latestBatches },
  };
}

// Mismatch summary per store from v_reconciliation rows (live uses "match"/"mismatch"; demo uses "matched").
export function mismatchesByOrg(reconRows) {
  if (!Array.isArray(reconRows)) return null;
  const out = {};
  for (const r of reconRows) {
    if (r.status !== "mismatch") continue;
    const m = (out[r.org_code] ||= { count: 0, oldest: null, newest: null });
    m.count += 1;
    if (!m.oldest || r.control_date < m.oldest) m.oldest = r.control_date;
    if (!m.newest || r.control_date > m.newest) m.newest = r.control_date;
  }
  return out;
}

// The one sentence at the top of the page.
export function headline(health) {
  const live = health.filter((s) => s.state !== "not_live");
  const attention = health.filter((s) => s.state === "attention");
  const notLive = health.length - live.length;
  const tail = notLive ? ` ${notLive} more ${notLive === 1 ? "is" : "are"} not live yet.` : "";
  if (!live.length) return { tone: "warn", text: `No store is sending data yet.${tail}`.trim() };
  if (!attention.length) {
    return { tone: "good", text: `All ${live.length} live store${live.length === 1 ? " is" : "s are"} healthy.${tail}` };
  }
  return {
    tone: "warn",
    text: `${attention.length} of ${live.length} live store${live.length === 1 ? "" : "s"} need${attention.length === 1 ? "s" : ""} attention.${tail}`,
  };
}

// Which stores can be compared with the previous period. A store is compared only when its data covers both whole
// periods: it was already sending sales when the previous period began, and its newest sales day is recent.
// Otherwise a store that stopped sending (e.g. 11 days of data against 30) would look like a big drop, and a store
// that just started would look like growth.
// coverage: { [org_code]: { first: 'YYYY-MM-DD' | null, last: 'YYYY-MM-DD' | null } } (unknown = no rule applied)
export function comparability(orgCodes, bounds, coverage = {}) {
  const lagLimit = addDays(bounds.to, -DATA_LAG_DAYS);
  const out = {};
  for (const code of orgCodes) {
    const c = coverage[code] || {};
    if (c.last && c.last < lagLimit) out[code] = { ok: false, reason: "behind", day: c.last };
    else if (c.first && c.first > bounds.prevFrom) out[code] = { ok: false, reason: "new", day: c.first };
    else out[code] = { ok: true };
  }
  return out;
}

// Headline KPIs for the period, and a fair change vs the previous period: only stores that have sales in both
// periods AND whose data covers both periods in full are compared (see comparability).
export function periodKpis(dailyRows, bounds, coverage = {}) {
  const cur = [];
  const prev = [];
  for (const r of dailyRows || []) {
    if (r.full_date >= bounds.from && r.full_date <= bounds.to) cur.push(r);
    else if (r.full_date >= bounds.prevFrom && r.full_date <= bounds.prevTo) prev.push(r);
  }
  const now = summarizeDailyKpis(cur);
  const orgsIn = (rows) => new Set(rows.filter((r) => Number(r.orders || 0) > 0).map((r) => r.org_code));
  const curOrgs = orgsIn(cur);
  const prevOrgs = orgsIn(prev);
  const all = [...new Set([...curOrgs, ...prevOrgs])].sort();
  const fair = comparability(all, bounds, coverage);
  const both = all.filter((o) => curOrgs.has(o) && prevOrgs.has(o) && fair[o].ok);
  const left = all.filter((o) => !both.includes(o));
  const a = summarizeDailyKpis(cur.filter((r) => both.includes(r.org_code)));
  const b = summarizeDailyKpis(prev.filter((r) => both.includes(r.org_code)));
  const change = (x, y) => (both.length && y > 0 ? (x - y) / y : null);
  const why = Object.fromEntries(
    left.map((o) => [
      o,
      !fair[o].ok
        ? fair[o]
        : { ok: false, reason: curOrgs.has(o) ? "no_previous" : "no_current", day: null },
    ]),
  );

  return {
    current: now,
    storesWithSales: [...curOrgs].sort(),
    compared: both,
    notCompared: left,
    why,
    change: {
      net_sales_php: change(a.net_sales_php, b.net_sales_php),
      orders: change(a.orders, b.orders),
      avg_order_value_php:
        a.avg_order_value_php != null && b.avg_order_value_php ? change(a.avg_order_value_php, b.avg_order_value_php) : null,
    },
  };
}

// Daily company series for every day of the period; days with no sales from any store are null (drawn as gaps),
// not zero, so a missing day never looks like a day with no sales.
export function dailySeriesWithGaps(dailyRows, from, to) {
  const byDay = new Map();
  for (const r of dailyRows || []) {
    if (r.full_date < from || r.full_date > to) continue;
    const prev = byDay.get(r.full_date) || { net_sales_php: 0, orders: 0, stores: new Set() };
    prev.net_sales_php += Number(r.net_sales_php || 0);
    prev.orders += Number(r.orders || 0);
    prev.stores.add(r.org_code);
    byDay.set(r.full_date, prev);
  }
  const out = [];
  for (let d = from; d <= to; d = addDays(d, 1)) {
    const v = byDay.get(d);
    out.push(v ? { date: d, net_sales_php: v.net_sales_php, orders: v.orders, stores: v.stores.size } : { date: d, net_sales_php: null, orders: null, stores: 0 });
  }
  return out;
}

// One series per store across the period. Inside the days the store's data covers, a day with no row is a day with
// no sales (0): low-volume stores sell on some days only. Before its first and after its newest sales day the value
// is null (no data yet), so the chart shows "no data" there instead of a fall to zero.
// coverage: { [org_code]: { first, last } }; without it, missing days stay null (the older, cautious behaviour).
export function dailySeriesByOrg(dailyRows, from, to, orgCodes, coverage = null) {
  const dates = [];
  for (let d = from; d <= to; d = addDays(d, 1)) dates.push(d);
  const idx = new Map(dates.map((d, i) => [d, i]));
  const byOrg = new Map(
    orgCodes.map((c) => {
      const cov = coverage?.[c];
      return [c, dates.map((d) => (cov?.first && cov?.last && d >= cov.first && d <= cov.last ? 0 : null))];
    }),
  );
  for (const r of dailyRows || []) {
    const i = idx.get(r.full_date);
    if (i == null || !byOrg.has(r.org_code)) continue;
    const arr = byOrg.get(r.org_code);
    arr[i] = (arr[i] || 0) + Number(r.net_sales_php || 0);
  }
  return {
    dates,
    series: orgCodes
      .map((c) => {
        const points = byOrg.get(c);
        const values = points.filter((v) => v != null);
        return {
          org_code: c,
          points,
          total: values.reduce((x, y) => x + y, 0),
          max: values.length ? Math.max(...values) : 0,
          through: coverage?.[c]?.last && coverage[c].last < to ? coverage[c].last : null,
        };
      })
      .filter((s) => s.points.some((v) => v != null)),
  };
}

export function lastDataDayByOrg(dailyRows) {
  const out = {};
  for (const r of dailyRows || []) {
    if (!(Number(r.orders || 0) > 0 || Number(r.net_sales_php || 0) !== 0)) continue;
    if (!out[r.org_code] || r.full_date > out[r.org_code]) out[r.org_code] = r.full_date;
  }
  return out;
}

// Each store's net sales in the period, its share of the total and its margin (the design's
// "revenue contribution" and "organization scorecard", folded into the store rows so the page stays short).
// Margin is recomputed from sums (A1), never averaged.
export function storeSales(dailyRows, bounds) {
  const byOrg = new Map();
  for (const r of dailyRows || []) {
    if (r.full_date < bounds.from || r.full_date > bounds.to) continue;
    if (!byOrg.has(r.org_code)) byOrg.set(r.org_code, []);
    byOrg.get(r.org_code).push(r);
  }
  const out = {};
  let total = 0;
  for (const [code, rows] of byOrg) {
    const k = summarizeDailyKpis(rows);
    out[code] = { net_sales_php: k.net_sales_php, orders: k.orders, gross_margin_pct: k.gross_margin_pct, share: null };
    total += k.net_sales_php;
  }
  for (const code of Object.keys(out)) out[code].share = total > 0 ? out[code].net_sales_php / total : null;
  return out;
}

// Everything the screen shows, from the rows it loaded.
// data: { organizations, connections, checkpoints, batches|null, reconciliation|null, heldByOrg|null,
//         dailyKpis, lastDataDay and firstDataDay (maps org_code -> YYYY-MM-DD: newest / oldest day with sales) }
export function buildExecutiveView(data, { bounds, today, now = new Date() }) {
  const orgs = (data.organizations || []).slice().sort((x, y) => (x.org_key ?? 0) - (y.org_key ?? 0));
  const mm = mismatchesByOrg(data.reconciliation);
  const lastDay = { ...lastDataDayByOrg(data.dailyKpis), ...(data.lastDataDay || {}) };
  const sales = storeSales(data.dailyKpis, bounds);
  const coverage = Object.fromEntries(
    orgs.map((o) => [o.org_code, { first: data.firstDataDay?.[o.org_code] || null, last: lastDay[o.org_code] || null }]),
  );

  const health = orgs.map((org) =>
    storeHealth({
      org,
      connection: (data.connections || []).find((c) => c.org_code === org.org_code) || null,
      checkpoints: (data.checkpoints || []).filter((c) => c.org_code === org.org_code),
      batches: data.batches ?? null,
      openHeld: data.heldByOrg ? data.heldByOrg[org.org_code] ?? 0 : null,
      mismatches: mm ? mm[org.org_code] || { count: 0, oldest: null, newest: null } : null,
      lastDataDay: lastDay[org.org_code] || null,
      today,
      now,
    }),
  );
  for (const h of health) h.sales = sales[h.org_code] || null;
  // Stores needing attention first, then healthy, then not live.
  const order = { attention: 0, healthy: 1, not_live: 2 };
  health.sort((x, y) => order[x.state] - order[y.state]);

  const freshness = warehouseFreshness(latest(health.map((s) => s.lastSuccessAt)), now);
  return {
    headline: headline(health),
    kpis: periodKpis(data.dailyKpis, bounds, coverage),
    coverage,
    health,
    freshness,
    series: dailySeriesWithGaps(data.dailyKpis, bounds.from, bounds.to),
    byOrg: dailySeriesByOrg(data.dailyKpis, bounds.from, bounds.to, orgs.map((o) => o.org_code), coverage),
  };
}
