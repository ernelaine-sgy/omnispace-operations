// Executive View logic: plain functions with no React or Supabase import, so node tests can load them
// (scripts/test_executive_view.mjs). The screen (components/ExecutiveScreen.js) only loads rows and draws.
//
// Design goals: one calm overview. Few numbers, each with a plain sentence; every store gets one health word;
// anything that needs attention says why in one line; details are one click away.

import { addDays } from "./olap.js";
import { summarizeDailyKpis } from "./kpiMath.js";
import { DEFAULT_THRESHOLDS, financialInsights, financialTotals, inventoryTurnover, policyFromRows, primaryKpis } from "./finance.js";
import { PERIOD_OPTIONS, periodBounds } from "./periods.js";

// Warehouse freshness rule (plan, idea 3). The warehouse sync is scheduled at 7 and 37 minutes past each hour
// (.github/workflows/warehouse-sync.yml), but GitHub drops or delays some scheduled runs, so up to 3 hours is fresh.
export const FRESH_HOURS = 3;
export const STALE_HOURS = 6;
// A store whose newest sales day is older than this many days before today needs a look.
export const DATA_LAG_DAYS = 2;

// The Executive Dashboard offers the same periods as every other screen (lib/periods.js): rolling windows, any day,
// month or year, all time and custom dates (user request, 21 Dec 2026). Each period ends on the latest complete day
// (yesterday, Manila), so a half-finished today never looks like a drop; the previous period is the same calendar
// span a month or a year earlier, or the same number of days right before (see periodBounds).
export const EXEC_RANGES = PERIOD_OPTIONS;

export function execBounds(rangeKey, today, pick = {}) {
  return periodBounds(rangeKey, today, pick);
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

// Warehouse freshness from the newest successful sync of any store. The state says whether the sync is running on
// time; newestDataAt (database update 59) says when new records last arrived, which a sync that found nothing new
// does not move (system review I-06). Both are shown, so "the sync ran" is never read as "new data arrived".
export function warehouseFreshness(lastSuccessAt, now = new Date(), newestDataAt = null) {
  const h = hoursSince(lastSuccessAt, now);
  const at = lastSuccessAt || null;
  const newestAt = newestDataAt || null;
  if (h == null) return { state: "unknown", label: "No successful sync yet", hours: null, at, newestAt };
  if (h < FRESH_HOURS) return { state: "fresh", label: "Up to date", hours: h, at, newestAt };
  if (h <= STALE_HOURS) return { state: "aging", label: "A little behind", hours: h, at, newestAt };
  return { state: "stale", label: "Out of date", hours: h, at, newestAt };
}

// Per-store freshness rows from api.data_freshness_v1() (database update 59), keyed by org_code. Null when the
// function is not there yet, so screens fall back to the sync time alone.
export function freshnessByOrg(rows) {
  if (!Array.isArray(rows)) return null;
  return Object.fromEntries(rows.map((r) => [r.org_code, r]));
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
      `${mismatches.count} day${mismatches.count === 1 ? "'s" : "s'"} totals don't match the organization` +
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
  if (!live.length) return { tone: "warn", text: `No organization is sending data yet.${tail}`.trim() };
  if (!attention.length) {
    return { tone: "good", text: `All ${live.length} live organization${live.length === 1 ? " is" : "s are"} healthy.${tail}` };
  }
  return {
    tone: "warn",
    text: `${attention.length} of ${live.length} live organization${live.length === 1 ? "" : "s"} need${attention.length === 1 ? "s" : ""} attention.${tail}`,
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
export function periodKpis(dailyRows, bounds, coverage = {}, policy = undefined) {
  const cur = [];
  const prev = [];
  for (const r of dailyRows || []) {
    if (r.full_date >= bounds.from && r.full_date <= bounds.to) cur.push(r);
    else if (r.full_date >= bounds.prevFrom && r.full_date <= bounds.prevTo) prev.push(r);
  }
  const now = summarizeDailyKpis(cur, policy);
  const orgsIn = (rows) => new Set(rows.filter((r) => Number(r.orders || 0) > 0).map((r) => r.org_code));
  const curOrgs = orgsIn(cur);
  const prevOrgs = orgsIn(prev);
  const all = [...new Set([...curOrgs, ...prevOrgs])].sort();
  // "All time" has no previous period: nothing is compared, and every organization says why.
  const fair = bounds.noPrevious
    ? Object.fromEntries(all.map((o) => [o, { ok: false, reason: "all_time" }]))
    : comparability(all, bounds, coverage);
  const both = all.filter((o) => curOrgs.has(o) && prevOrgs.has(o) && fair[o].ok);
  const left = all.filter((o) => !both.includes(o));
  const a = summarizeDailyKpis(cur.filter((r) => both.includes(r.org_code)), policy);
  const b = summarizeDailyKpis(prev.filter((r) => both.includes(r.org_code)), policy);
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

// One panel per organization for the BI "Organization comparison" trend, for any daily metric (key: a v_daily_kpis
// column). Up to an organization's newest day with orders, a day with no row is a day with no sales (0); after it the
// value is null and `through` names that day, so the chart shows a gap marked "no data synced", never a fall to zero.
// An organization with no orders in the period gets all nulls and `empty: true`. A null in a row (for example gross
// profit for a store that sends no product costs) stays null. orgCodes keep their order (the organization order).
export function comparisonPanels(dailyRows, orgCodes, from, to, key) {
  const dates = [];
  for (let d = from; d <= to; d = addDays(d, 1)) dates.push(d);
  return {
    dates,
    panels: orgCodes.map((code) => {
      const rows = (dailyRows || []).filter((r) => r.org_code === code && r.full_date >= from && r.full_date <= to);
      const salesDays = rows.filter((r) => Number(r.orders || 0) > 0).map((r) => r.full_date).sort();
      const last = salesDays.length ? salesDays[salesDays.length - 1] : null;
      const at = new Map(rows.map((r) => [r.full_date, r[key]]));
      const points = dates.map((d) => {
        if (!last || d > last) return null;
        if (!at.has(d)) return 0;
        const v = at.get(d);
        return v == null ? null : Number(v);
      });
      return { org_code: code, points, through: last && last < to ? last : null, empty: !last };
    }),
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
export function storeSales(dailyRows, bounds, policy = undefined) {
  const byOrg = new Map();
  for (const r of dailyRows || []) {
    if (r.full_date < bounds.from || r.full_date > bounds.to) continue;
    if (!byOrg.has(r.org_code)) byOrg.set(r.org_code, []);
    byOrg.get(r.org_code).push(r);
  }
  const out = {};
  let total = 0;
  for (const [code, rows] of byOrg) {
    const k = summarizeDailyKpis(rows, policy);
    out[code] = { net_sales_php: k.net_sales_php, revenue_php: k.revenue_php, gross_profit_php: k.gross_profit_php, orders: k.orders, gross_margin_pct: k.gross_margin_pct, share: null };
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
  const policy = policyFromRows(data.policy);
  const sales = storeSales(data.dailyKpis, bounds, policy);
  const coverage = Object.fromEntries(
    orgs.map((o) => [o.org_code, { first: data.firstDataDay?.[o.org_code] || null, last: lastDay[o.org_code] || null }]),
  );

  const fresh = freshnessByOrg(data.freshness);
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
  for (const h of health) {
    h.sales = sales[h.org_code] || null;
    h.newestDataAt = fresh?.[h.org_code]?.newest_data_at || null;
    h.newestSalesAt = fresh?.[h.org_code]?.newest_sales_at || null;
  }
  // Stores needing attention first, then healthy, then not live.
  const order = { attention: 0, healthy: 1, not_live: 2 };
  health.sort((x, y) => order[x.state] - order[y.state]);

  const freshness = warehouseFreshness(
    latest(health.map((s) => s.lastSuccessAt)),
    now,
    fresh ? latest(health.map((s) => s.newestDataAt)) : null,
  );
  const kpis = periodKpis(data.dailyKpis, bounds, coverage, policy);
  const names = Object.fromEntries(orgs.map((o) => [o.org_code, o.org_name || o.org_code]));
  return {
    headline: headline(health),
    kpis,
    finance: executiveFinance(data, bounds, kpis.compared, names),
    coverage,
    health,
    freshness,
    series: dailySeriesWithGaps(data.dailyKpis, bounds.from, bounds.to),
    byOrg: dailySeriesByOrg(data.dailyKpis, bounds.from, bounds.to, orgs.map((o) => o.org_code), coverage),
  };
}

// ---- Business views for the Executive Dashboard (data review, 19 Dec 2026) ----

const monthDays = (ym) => {
  const [y, m] = ym.split("-").map(Number);
  return new Date(Date.UTC(y, m, 0)).getUTCDate();
};

// "Are we on track this month?" Month-to-date net sales per store against its monthly target, with a straight-line
// projection to month end from the days that have data. Only complete days count (up to yesterday), and a store
// whose data stops earlier is projected from its own days and flagged, never shown as a collapse.
// targets: v_target_vs_actual rows; lastDataDay: { org_code: 'YYYY-MM-DD' }.
export function monthToDate(dailyRows, targets, today, lastDataDay = {}) {
  const yesterday = addDays(today, -1);
  const ym = yesterday.slice(0, 7);
  const first = `${ym}-01`;
  const days = monthDays(ym);
  const out = [];
  const monthTargets = (targets || []).filter((t) => t.year_month === ym && t.metric === "net_sales");
  for (const t of monthTargets) {
    const code = t.org_code;
    const rows = (dailyRows || []).filter((r) => r.org_code === code && r.full_date >= first && r.full_date <= yesterday);
    const actual = rows.reduce((a, r) => a + Number(r.net_sales_php || 0), 0);
    const last = lastDataDay[code] || null;
    const through = [yesterday, last || yesterday].sort()[0];
    const covered = through >= first ? Number(through.slice(8, 10)) : 0;
    const target = Number(t.target_amount_php || 0);
    const projected = covered > 0 ? (actual / covered) * days : null;
    const state = !covered ? "no_data" : last && last < yesterday ? "partial" : projected >= target ? "on_track" : "behind";
    out.push({
      org_code: code,
      month: ym,
      target,
      actual,
      daysCovered: covered,
      daysElapsed: Number(yesterday.slice(8, 10)),
      daysInMonth: days,
      projected,
      attainmentSoFar: target > 0 ? actual / target : null,
      projectedAttainment: target > 0 && projected != null ? projected / target : null,
      through: last && last < yesterday ? last : null,
      state,
    });
  }
  return out.sort((a, b) => String(a.org_code).localeCompare(String(b.org_code)));
}

// Trailing average over `window` known values (null stays null), to show the trend under daily noise.
export function movingAverage(points, window = 7) {
  return points.map((v, i) => {
    if (v == null) return null;
    const slice = points.slice(Math.max(0, i - window + 1), i + 1).filter((x) => x != null);
    return slice.length >= Math.min(window, 3) ? slice.reduce((a, b) => a + b, 0) / slice.length : null;
  });
}

// Stock that needs a decision: best sellers that are out of stock (sales being lost) and stock value that has not
// sold in 30 days (cash tied up). inventory: v_inventory_current rows.
export function stockRisks(inventory) {
  const rows = inventory || [];
  const outSellers = rows
    .filter((r) => r.stock_status === "Out of stock" && Number(r.units_sold_30d || 0) > 0)
    .sort((a, b) => Number(b.units_sold_30d || 0) - Number(a.units_sold_30d || 0));
  const byOrg = {};
  for (const r of rows) {
    const o = (byOrg[r.org_code] ||= { value: 0, idleValue: 0, products: 0, idleProducts: 0 });
    const v = Number(r.inventory_value_php || 0);
    o.value += v;
    o.products += 1;
    if (!(Number(r.units_sold_30d || 0) > 0) && Number(r.quantity_on_hand || 0) > 0) {
      o.idleValue += v;
      o.idleProducts += 1;
    }
  }
  const total = Object.values(byOrg).reduce((a, o) => a + o.value, 0);
  const idle = Object.values(byOrg).reduce((a, o) => a + o.idleValue, 0);
  return { outSellers, byOrg, value: total, idleValue: idle, idleShare: total > 0 ? idle / total : null };
}

// The few things an executive should act on, most serious first, each in one plain sentence.
// Inputs are what the dashboard already loaded; anything not visible arrives as null and is skipped.
export function attentionItems({ health = [], mtd = [], risks = null, names = {} }) {
  const items = [];
  const name = (c) => names[c] || c;
  for (const s of health) {
    if (s.state !== "attention") continue;
    const lag = s.reasons.find((r) => r.startsWith("No sales data after"));
    if (lag) items.push({ level: "high", kind: "data", text: `${name(s.org_code)}: ${lag.replace(/\.$/, "")}, so its recent sales are missing from every figure.` });
  }
  for (const m of mtd) {
    if (m.state === "behind") {
      items.push({
        level: "medium",
        kind: "target",
        text: `${name(m.org_code)} is heading for ${(m.projectedAttainment * 100).toFixed(0)}% of this month's target at its current pace.`,
      });
    }
  }
  if (risks) {
    const top = risks.outSellers.slice(0, 3);
    if (top.length) {
      items.push({
        level: "medium",
        kind: "stock",
        text: `${risks.outSellers.length} selling product${risks.outSellers.length === 1 ? " is" : "s are"} out of stock, led by ${top
          .map((r) => `${r.product_name} (${name(r.org_code)}, ${Number(r.units_sold_30d).toLocaleString("en-PH")} sold in 30 days)`)
          .join(", ")}.`,
      });
    }
    for (const [code, o] of Object.entries(risks.byOrg)) {
      if (o.value > 0 && o.idleValue / o.value >= 0.5) {
        items.push({
          level: "low",
          kind: "stock",
          text: `${name(code)}: ${Math.round((o.idleValue / o.value) * 100)}% of its stock value (₱${Math.round(o.idleValue).toLocaleString("en-PH")}) has not sold in 30 days.`,
        });
      }
    }
  }
  const order = { high: 0, medium: 1, low: 2 };
  return items.sort((a, b) => order[a.level] - order[b.level]);
}

// ---- Financial KPIs for the Executive Dashboard (financial calculation layer, lib/finance.js) ----

const daysInMonthOf = (iso) => monthDays(iso.slice(0, 7));

// Thresholds per scope from api.v_kpi_thresholds rows: the scope's own row, else the '*' default, else the built-in
// defaults (the same as the database seed).
export function thresholdsFor(rows, scope) {
  const out = { ...DEFAULT_THRESHOLDS };
  const pick = (r) => ({ kind: r.kind, success: num(r.success_value), warning: num(r.warning_value), low: num(r.range_low), high: num(r.range_high) });
  for (const r of rows || []) if (r.scope === "*") out[r.kpi_code] = pick(r);
  for (const r of rows || []) if (r.scope === scope) out[r.kpi_code] = pick(r);
  return out;
}
const num = (v) => (v == null || v === "" ? null : Number(v));

// Targets of one scope for the period, from api.v_kpi_targets rows (approved by a Super Admin). Revenue, net sales and
// orders add up: each month's target counts for the share of its days inside the period, and only when every month
// has one. Ratios (margin, growth, AOV, turnover) take the target of the month the period ends in. Net sales fall back
// to the organization's own monthly targets (v_target_vs_actual), marked as such.
export function periodTargets(kpiTargetRows, storeTargetRows, scope, bounds) {
  const months = [];
  for (let m = `${bounds.from.slice(0, 7)}-01`; m <= bounds.to; ) {
    months.push(m);
    const [y, mo] = m.split("-").map(Number);
    m = `${mo === 12 ? y + 1 : y}-${String(mo === 12 ? 1 : mo + 1).padStart(2, "0")}-01`;
  }
  const share = (m) => {
    const end = `${m.slice(0, 7)}-${String(daysInMonthOf(m)).padStart(2, "0")}`;
    const a = m > bounds.from ? m : bounds.from;
    const b = end < bounds.to ? end : bounds.to;
    return (daysBetweenIso(a, b) + 1) / daysInMonthOf(m);
  };
  const rows = (kpiTargetRows || []).filter((r) => r.scope === scope);
  const at = (kpi, m) => rows.find((r) => r.kpi_code === kpi && String(r.target_month).slice(0, 10) === m);
  const targets = {};
  const basis = {};
  for (const kpi of ["total_revenue", "net_sales", "completed_orders"]) {
    const list = months.map((m) => at(kpi, m));
    if (list.length && list.every(Boolean)) targets[kpi] = list.reduce((a, r, i) => a + Number(r.target_value) * share(months[i]), 0);
  }
  const endMonth = months[months.length - 1];
  for (const kpi of ["net_sales_growth_pct", "gross_margin_pct", "avg_order_value", "inventory_turnover"]) {
    const r = endMonth ? at(kpi, endMonth) : null;
    if (r) targets[kpi] = Number(r.target_value);
  }
  if (targets.net_sales == null && scope !== "ALL") {
    const st = months.map((m) => (storeTargetRows || []).find((t) => t.org_code === scope && t.metric === "net_sales" && t.year_month === m.slice(0, 7)));
    if (st.length && st.every(Boolean)) {
      targets.net_sales = st.reduce((a, t, i) => a + Number(t.target_amount_php) * share(months[i]), 0);
      basis.net_sales = "organization";
    }
  }
  return { targets, basis };
}
const daysBetweenIso = (a, b) => Math.round((Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86400000);

// The seven KPIs for the group and each organization, the reconciliation, and the insights.
// data: { dailyKpis, policy rows|null, kpiTargets rows|null, kpiThresholds rows|null, inventoryDaily rows|null, targets }
// compared: organizations whose data covers both periods (periodKpis); names: org_code -> name.
export function executiveFinance(data, bounds, compared, names = {}) {
  const policy = policyFromRows(data.policy);
  const rows = data.dailyKpis || [];
  const inPeriod = (r, a, b) => r.full_date >= a && r.full_date <= b;
  const cur = rows.filter((r) => inPeriod(r, bounds.from, bounds.to));
  const prev = bounds.noPrevious ? [] : rows.filter((r) => inPeriod(r, bounds.prevFrom, bounds.prevTo));
  const codes = [...new Set(cur.filter((r) => Number(r.orders || 0) > 0 || Number(r.net_sales_php || 0) !== 0).map((r) => r.org_code))].sort();
  const totals = (list) => financialTotals(list, policy);
  const curAll = totals(cur);
  const comparable = !bounds.noPrevious && compared.length > 0;
  const prevAll = comparable ? totals(prev.filter((r) => compared.includes(r.org_code))) : null;
  const baseAll = comparable ? totals(cur.filter((r) => compared.includes(r.org_code))) : null;
  const perOrg = {};
  for (const c of codes) {
    const ok = !bounds.noPrevious && compared.includes(c);
    perOrg[c] = { cur: totals(cur.filter((r) => r.org_code === c)), prev: ok ? totals(prev.filter((r) => r.org_code === c)) : null, comparable: ok };
  }
  const turnover = data.inventoryDaily
    ? inventoryTurnover(data.inventoryDaily, Object.fromEntries(codes.map((c) => [c, perOrg[c].cur.cogs_php])), bounds.from, bounds.to, policy)
    : { value: null, status: "unavailable", byOrg: {}, reason: "needs_update" };
  const kpisFor = (scope, c, p, ok, base, turn) => {
    const t = periodTargets(data.kpiTargets, data.targets, scope, bounds);
    return primaryKpis(c, p, { comparable: ok, turnover: turn, targets: t.targets, targetBasis: t.basis, thresholds: thresholdsFor(data.kpiThresholds, scope), base });
  };
  const group = kpisFor("ALL", curAll, prevAll, comparable, baseAll, turnover);
  const orgs = Object.fromEntries(
    codes.map((c) => {
      const o = perOrg[c];
      const turn = turnover.byOrg?.[c] ? { value: turnover.byOrg[c].value, status: turnover.byOrg[c].status } : { value: null, status: "unavailable" };
      return [c, kpisFor(c, o.cur, o.prev, o.comparable, null, turn)];
    }),
  );
  const missed = [];
  for (const [scope, list] of [["ALL", group], ...Object.entries(orgs)]) {
    for (const k of list) {
      if (!["failure", "warning"].includes(k.status) || k.target == null) continue;
      missed.push({
        code: scope,
        name: scope === "ALL" ? "The group" : names[scope] || scope,
        kpi: k.code,
        label: k.label,
        status: k.status,
        evidence: `${k.label} ${fmtKpi(k, k.value)} against a target of ${fmtKpi(k, k.target)}.`,
      });
    }
  }
  const insights = financialInsights(
    [
      { code: "ALL", name: "The group", cur: curAll, prev: prevAll, comparable },
      ...codes.map((c) => ({ code: c, name: names[c] || c, ...perOrg[c] })),
    ],
    { targetsMissed: missed },
  );
  return { policy, current: curAll, previous: prevAll, kpis: group, orgs, perOrg, turnover, insights, codes };
}

// Display of a KPI value (also used in insight sentences).
export function fmtKpi(k, v) {
  if (v == null || Number.isNaN(v)) return "N/A";
  if (k.unit === "money") return `₱${Math.round(v).toLocaleString("en-PH")}`;
  if (k.unit === "pct") return `${Number(v).toFixed(1)}%`;
  if (k.unit === "ratio") return `${Number(v).toFixed(2)}×`;
  return Math.round(v).toLocaleString("en-PH");
}
