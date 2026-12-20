// Decision support logic shared by the Action Center, the profit bridge and the notification bell. Pure functions:
// no React, no network, so scripts/test_decision.mjs can check every rule with plain Node.

export const SEVERITY_ORDER = { critical: 0, high: 1, medium: 2, low: 3 };
export const SEVERITY_LABEL = { critical: "Critical", high: "High", medium: "Medium", low: "Low", info: "Info" };
export const SEVERITY_TONE = { critical: "danger", high: "danger", medium: "warning", low: "neutral", info: "info" };

export const INSIGHT_STATUS_LABEL = {
  open: "New",
  acknowledged: "Seen",
  in_action: "Action under way",
  resolved: "Resolved",
  dismissed: "Dismissed",
  cleared: "Cleared",
};
export const ACTIVE_INSIGHT = ["open", "acknowledged", "in_action"];

export const ACTION_STATUS_LABEL = { open: "To do", in_progress: "In progress", done: "Done", cancelled: "Cancelled" };
export const ACTION_PRIORITY_LABEL = { high: "High", medium: "Medium", low: "Low" };

// Moves the database allows from each action status (api.action_update; "done" only through api.action_close).
export const ACTION_MOVES = { open: ["in_progress", "cancelled", "done"], in_progress: ["cancelled", "done"], done: [], cancelled: [] };
export const canMove = (from, to) => (ACTION_MOVES[from] || []).includes(to);

export const AUDIENCE_LABEL = { business: "Business", data: "Data quality" };

// Insights, most urgent first: active before closed, then severity, then money at stake, then newest.
export function sortInsights(rows) {
  return [...(rows || [])].sort((a, b) => {
    const act = Number(!ACTIVE_INSIGHT.includes(a.status)) - Number(!ACTIVE_INSIGHT.includes(b.status));
    if (act) return act;
    const sev = (SEVERITY_ORDER[a.severity] ?? 9) - (SEVERITY_ORDER[b.severity] ?? 9);
    if (sev) return sev;
    const imp = (Number(b.impact_php) || 0) - (Number(a.impact_php) || 0);
    if (imp) return imp;
    return String(b.last_detected_at || "").localeCompare(String(a.last_detected_at || ""));
  });
}

export function filterInsights(rows, { status = "active", severity = "all", org = "all", audience = "all" } = {}) {
  return (rows || []).filter(
    (r) =>
      (status === "all" || (status === "active" ? ACTIVE_INSIGHT.includes(r.status) : r.status === status)) &&
      (severity === "all" || r.severity === severity) &&
      (org === "all" || r.org_code === org) &&
      (audience === "all" || r.audience === audience),
  );
}

// Counts for the summary strip.
export function insightCounts(rows) {
  const active = (rows || []).filter((r) => ACTIVE_INSIGHT.includes(r.status));
  return {
    active: active.length,
    high: active.filter((r) => r.severity === "high" || r.severity === "critical").length,
    unassigned: active.filter((r) => r.status !== "in_action").length,
    atStake: active.reduce((s, r) => s + (Number(r.impact_php) || 0), 0),
  };
}

// Actions grouped the way people work through them. `today` is an ISO date in Manila.
export function groupActions(rows, today) {
  const g = { overdue: [], open: [], in_progress: [], done: [], cancelled: [] };
  for (const a of rows || []) {
    if ((a.status === "open" || a.status === "in_progress") && a.due_date < today) g.overdue.push(a);
    else (g[a.status] || g.open).push(a);
  }
  const byDue = (a, b) => String(a.due_date).localeCompare(String(b.due_date)) || (a.action_id - b.action_id);
  const byClosed = (a, b) => String(b.closed_at || "").localeCompare(String(a.closed_at || ""));
  g.overdue.sort(byDue);
  g.open.sort(byDue);
  g.in_progress.sort(byDue);
  g.done.sort(byClosed);
  g.cancelled.sort(byClosed);
  return g;
}

export function daysBetween(fromIso, toIso) {
  return Math.round((Date.parse(`${toIso}T00:00:00Z`) - Date.parse(`${fromIso}T00:00:00Z`)) / 86400000);
}

export function dueLabel(due, today, status) {
  if (status === "done" || status === "cancelled") return null;
  const d = daysBetween(today, due);
  if (d < 0) return { text: `${-d} day${d === -1 ? "" : "s"} overdue`, tone: "danger" };
  if (d === 0) return { text: "Due today", tone: "warning" };
  if (d === 1) return { text: "Due tomorrow", tone: "warning" };
  return { text: `Due in ${d} days`, tone: "neutral" };
}

// Did the measured outcome move the right way? `better` comes from the KPI dictionary (higher, lower, neutral).
export function outcomeVerdict(action) {
  const base = action?.baseline?.value;
  const out = action?.outcome?.value;
  if (base == null || out == null) return { state: "unmeasured", text: "No measured outcome" };
  const b = Number(base);
  const o = Number(out);
  const change = o - b;
  const rel = b !== 0 ? change / Math.abs(b) : null;
  if (action.outcome?.same_window_as_baseline) {
    return { state: "no_new_data", text: "No new data since the decision, so the outcome is not measured yet", change, rel };
  }
  if (Math.abs(change) < 1e-9 || action.metric_better === "neutral") return { state: "flat", text: "No change", change, rel };
  const good = action.metric_better === "lower" ? change < 0 : change > 0;
  return { state: good ? "improved" : "worse", text: good ? "Improved" : "Got worse", change, rel };
}

// Default due date for a new action: 7 days from today for high severity, 14 otherwise.
export function defaultDue(today, severity) {
  const d = new Date(`${today}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + (severity === "high" || severity === "critical" ? 7 : 14));
  return d.toISOString().slice(0, 10);
}

// Suggested action title from an insight (the person edits it before saving).
export function suggestedActionTitle(insight) {
  const store = insight?.org_name || insight?.org_code || "the organization";
  switch (insight?.rule_code) {
    case "sales_drop":
      return `Find and fix the drop in sales at ${store}`;
    case "margin_drop":
      return `Review pricing, discounts and returns at ${store}`;
    case "category_margin_drop":
      return `Review ${insight.subject} pricing and costs at ${store}`;
    case "stock_cover_low":
      return `Review replenishment for fast sellers at ${store}`;
    case "excess_stock":
      return `Plan sell-down of slow stock at ${store}`;
    case "target_pace":
      return `Agree a recovery plan for this month's target at ${store}`;
    case "data_stale":
      return `Restore the data sync with ${store}`;
    case "held_records":
      return `Clear held records from ${store}`;
    case "reconciliation_mismatch":
      return `Resolve total differences with ${store}`;
    default:
      return `Follow up: ${insight?.title || "insight"}`;
  }
}

// ---------------------------------------------------------------- profit bridge

// Turns api.profit_bridge_v1 into waterfall rows: opening bar, one floating bar per step, closing bar. Each row has
// base (invisible part) and value (visible part) so a stacked bar chart draws the waterfall, and the steps reconcile:
// opening + sum(steps) = closing.
export function waterfallRows(bridge) {
  if (!bridge) return [];
  const open = Number(bridge.opening_gross_profit) || 0;
  const close = Number(bridge.closing_gross_profit) || 0;
  const rows = [{ key: "opening", label: "Prior period", kind: "total", amount: open, start: 0, end: open }];
  let run = open;
  for (const s of bridge.steps || []) {
    const a = Number(s.amount) || 0;
    rows.push({ key: s.key, label: s.label, kind: a >= 0 ? "up" : "down", amount: a, start: run, end: run + a, explain: s.explain });
    run += a;
  }
  rows.push({ key: "closing", label: "This period", kind: "total", amount: close, start: 0, end: close });
  return rows.map((r) => ({ ...r, base: Math.min(r.start, r.end), value: Math.abs(r.end - r.start) }));
}

// True when the steps add up to the change to the cent (the database guarantees it; the screen checks it again).
export function bridgeReconciles(bridge) {
  if (!bridge) return false;
  const sum = (bridge.steps || []).reduce((s, x) => s + Math.round(Number(x.amount) * 100), 0);
  return sum === Math.round((Number(bridge.closing_gross_profit) - Number(bridge.opening_gross_profit)) * 100);
}

// The one-line explanation shown above the waterfall: which step moved profit most.
export function bridgeHeadline(bridge, money) {
  if (!bridge) return "";
  const change = Number(bridge.change) || 0;
  const steps = [...(bridge.steps || [])].sort((a, b) => Math.abs(b.amount) - Math.abs(a.amount));
  const top = steps[0];
  const dir = change > 0 ? "rose" : change < 0 ? "fell" : "did not change";
  if (!top || Math.abs(Number(top.amount)) < 0.005) return `Gross profit ${dir}.`;
  const groups = [...(bridge.groups || [])].sort((a, b) => Math.abs(b.change) - Math.abs(a.change));
  const g = groups[0];
  const lead = `Gross profit ${dir}${change ? ` by ${money(Math.abs(change))}` : ""}. The biggest driver was ${top.label.toLowerCase()} (${top.amount > 0 ? "+" : "−"}${money(Math.abs(top.amount))})`;
  return g && Math.abs(Number(g.change)) > 0 ? `${lead}; by ${bridge.group_by}, ${g.group} moved most (${g.change > 0 ? "+" : "−"}${money(Math.abs(g.change))}).` : `${lead}.`;
}

// Same-length prior period ending the day before `from` (ISO dates).
export function priorPeriod(from, to) {
  const days = daysBetween(from, to) + 1;
  const f = new Date(`${from}T00:00:00Z`);
  const pt = new Date(f);
  pt.setUTCDate(pt.getUTCDate() - 1);
  const pf = new Date(f);
  pf.setUTCDate(pf.getUTCDate() - days);
  return { prevFrom: pf.toISOString().slice(0, 10), prevTo: pt.toISOString().slice(0, 10) };
}

// ---------------------------------------------------------------- notifications
export function unreadCount(rows) {
  return (rows || []).filter((n) => !n.read_at).length;
}

// Only in-app paths are ever followed from a notification (the database also refuses anything else).
export function safeLink(link) {
  return typeof link === "string" && /^\/[A-Za-z0-9/_?=&%.-]*$/.test(link) && !link.startsWith("//") ? link : null;
}

// ---------------------------------------------------------------- recognized measures
// The KPI dictionary's net sales are after returns. Daily KPI rows from migration 40 carry *_after_returns_php; this
// swaps them into the fields every screen already reads, so all screens agree. Older rows (before migration 40 is
// live) pass through unchanged, and `recognized` tells the screen which definition it is showing.
export function recognizedRows(rows) {
  const list = rows || [];
  const has = list.some((r) => r && r.net_sales_after_returns_php !== undefined);
  if (!has) return { rows: list, recognized: false };
  return {
    recognized: true,
    rows: list.map((r) => ({
      ...r,
      net_sales_before_returns_php: r.net_sales_php,
      net_sales_php: Number(r.net_sales_after_returns_php),
      gross_profit_php: r.gross_profit_after_returns_php == null ? null : Number(r.gross_profit_after_returns_php),
      net_sales_costed_php: r.net_sales_costed_after_returns_php == null ? r.net_sales_costed_php : Number(r.net_sales_costed_after_returns_php),
      cogs_php: r.cogs_after_returns_php == null ? r.cogs_php : Number(r.cogs_after_returns_php),
    })),
  };
}

// First day of the month `back` months before the month of `iso` ('YYYY-MM-DD'), e.g. ('2026-12-19', 2) -> '2026-10-01'.
export function monthStartBack(iso, back = 0) {
  const d = new Date(`${iso.slice(0, 7)}-01T00:00:00Z`);
  d.setUTCMonth(d.getUTCMonth() - back);
  return d.toISOString().slice(0, 10);
}

// Monthly net sales targets with `actual` counted after returns, the same figure the Executive Dashboard uses
// (monthToDate in lib/executive.js): v_target_vs_actual's own `actual` comes from v_daily_kpis.net_sales_php, which
// is before returns. Only complete days count (up to yesterday). dailyRows: raw v_daily_kpis rows covering the
// target months. When those rows have no after-returns column (older database, demo data) the targets are left as
// they are, so a screen never mixes the two bases. The view's own figure stays on each row as actual_before_returns.
export function targetsAfterReturns(targets, dailyRows, today) {
  const list = targets || [];
  const rows = dailyRows || [];
  if (!rows.some((r) => r && r.net_sales_after_returns_php !== undefined)) return list;
  const y = new Date(`${today}T00:00:00Z`);
  y.setUTCDate(y.getUTCDate() - 1);
  const yesterday = y.toISOString().slice(0, 10);
  const sums = new Map();
  for (const r of rows) {
    if (!r || r.full_date > yesterday) continue;
    const key = `${r.org_code}|${String(r.full_date).slice(0, 7)}`;
    sums.set(key, (sums.get(key) || 0) + Number(r.net_sales_after_returns_php || 0));
  }
  return list.map((t) => {
    if (t.metric !== "net_sales") return t;
    const key = `${t.org_code}|${t.year_month}`;
    return { ...t, actual_before_returns: t.actual, actual: sums.has(key) ? sums.get(key) : null };
  });
}
