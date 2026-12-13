// Dashboard data: reads ONLY the M5 reporting views through the api schema (security_invoker views, so RLS decides
// what the signed-in user sees). No SQL is built here. KPI arithmetic follows System Documentation 20.9 / 21.4 and
// amendment A1 (approved 2026-12-13):
//   * revenue measures include every Completed line;
//   * cost measures (COGS, gross profit, margin, operating profit) come only from costed lines, are never computed
//     with a cost of 0, and are always shown with their cost coverage;
//   * 0% coverage = "Not tracked" (KpopHAVEN today).
import { addDays, daysBetween } from "./format.js";

const PAGE = 1000;

/** PostgREST returns at most 1000 rows per request: page with a stable order. */
export async function fetchAll(makeQuery) {
  const rows = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await makeQuery().range(from, from + PAGE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < PAGE) break;
  }
  return rows;
}

const n = (v) => (v === null || v === undefined ? 0 : Number(v));
const sumBy = (rows, key) => rows.reduce((s, r) => s + n(r[key]), 0);
/** Sum of a nullable measure: NULL when no row has a value (never turns "unknown" into 0). */
const sumNullable = (rows, key) => {
  const vals = rows.map((r) => r[key]).filter((v) => v !== null && v !== undefined);
  return vals.length ? vals.reduce((s, v) => s + Number(v), 0) : null;
};
const round = (v, d) => (v === null || !Number.isFinite(v) ? null : Math.round(v * 10 ** d) / 10 ** d);

/**
 * Headline KPIs for a set of v_daily_kpis rows (any mix of days and organizations).
 * costStatus: "tracked" (100% coverage), "partial", "not_tracked" (0%), or "no_sales".
 */
export function summarize(rows) {
  const netSales = sumBy(rows, "net_sales_php");
  const netCosted = sumBy(rows, "net_sales_costed_php");
  const orders = sumBy(rows, "orders");
  const units = sumBy(rows, "units");
  const gross = sumBy(rows, "gross_php");
  const discounts = sumBy(rows, "discount_php");
  const grossProfit = sumNullable(rows, "gross_profit_php");
  const cogs = sumNullable(rows, "cogs_php");
  const operatingProfit = sumNullable(rows, "operating_profit_php");
  const coverage = netSales > 0 ? round((100 * netCosted) / netSales, 1) : null;
  const costStatus = netSales <= 0 ? "no_sales" : netCosted <= 0 ? "not_tracked" : coverage >= 99.95 ? "tracked" : "partial";
  return {
    netSales: round(netSales, 2),
    gross: round(gross, 2),
    discounts: round(discounts, 2),
    taxes: round(sumBy(rows, "tax_php"), 2),
    shipping: round(sumBy(rows, "shipping_php"), 2),
    totalCollected: round(sumBy(rows, "total_php"), 2),
    orders,
    units,
    lines: sumBy(rows, "lines"),
    avgOrderValue: orders > 0 ? round(netSales / orders, 2) : null,
    discountRatePct: gross > 0 ? round((100 * discounts) / gross, 1) : null,
    returnedUnits: sumBy(rows, "returned_units"),
    returnRatePct: units > 0 ? round((100 * sumBy(rows, "returned_units")) / units, 1) : null,
    refunds: round(sumBy(rows, "refund_php"), 2),
    expenses: round(sumBy(rows, "expenses_php"), 2),
    netSalesCosted: round(netCosted, 2),
    costCoveragePct: coverage,
    costStatus,
    cogs: costStatus === "not_tracked" || costStatus === "no_sales" ? null : round(cogs, 2),
    grossProfit: costStatus === "not_tracked" || costStatus === "no_sales" ? null : round(grossProfit, 2),
    grossMarginPct: netCosted > 0 && grossProfit !== null ? round((100 * grossProfit) / netCosted, 1) : null,
    operatingProfit: costStatus === "not_tracked" || costStatus === "no_sales" ? null : round(operatingProfit, 2),
    days: new Set(rows.map((r) => r.full_date)).size,
  };
}

/** Growth against the previous period of the same length (21.4): null when the previous period had no sales. */
export const growthPct = (cur, prev) => (prev > 0 ? round((100 * (cur - prev)) / prev, 1) : null);

/** The period immediately before [from, to] with the same number of days. */
export function previousPeriod(from, to) {
  const len = daysBetween(from, to) + 1;
  return { from: addDays(from, -len), to: addDays(from, -1) };
}

/** Daily company series for the trend chart: one point per day in [from, to], 0 where nothing sold. */
export function dailySeries(rows, from, to) {
  const byDay = new Map();
  for (const r of rows) byDay.set(r.full_date, (byDay.get(r.full_date) || 0) + n(r.net_sales_php));
  const out = [];
  for (let d = from; d <= to; d = addDays(d, 1)) out.push({ day: d, netSales: round(byDay.get(d) || 0, 2) });
  return out;
}

/** Channel shares from v_channel_share_monthly(_company) rows, summed over the months in range. Shares by orders and
 *  by net sales; Walk-in, Online and Unmapped always present (a channel with no sales shows 0%, 21.4). */
export function channelShares(rows, channels) {
  const t = Object.fromEntries(channels.map((c) => [c, { orders: 0, netSales: 0 }]));
  for (const r of rows) {
    if (!t[r.channel_type]) t[r.channel_type] = { orders: 0, netSales: 0 };
    t[r.channel_type].orders += n(r.orders);
    t[r.channel_type].netSales += n(r.net_sales_php);
  }
  const totO = Object.values(t).reduce((s, v) => s + v.orders, 0);
  const totN = Object.values(t).reduce((s, v) => s + v.netSales, 0);
  return Object.entries(t).map(([channel, v]) => ({
    channel,
    orders: v.orders,
    netSales: round(v.netSales, 2),
    ordersSharePct: totO > 0 ? round((100 * v.orders) / totO, 1) : 0,
    netSalesSharePct: totN > 0 ? round((100 * v.netSales) / totN, 1) : 0,
  }));
}

/** Everything the dashboard shows for [from, to] and an optional organization code. */
export async function loadDashboard(supabase, { from, to, orgCode }) {
  const api = supabase.schema("api");
  const prev = previousPeriod(from, to);
  const kpiQuery = (a, b) => () => {
    let q = api.from("v_daily_kpis").select("*").gte("full_date", a).lte("full_date", b);
    if (orgCode) q = q.eq("org_code", orgCode);
    return q.order("full_date").order("org_key");
  };
  const months = [from.slice(0, 7), to.slice(0, 7)];
  const shareQuery = () => {
    let q = orgCode
      ? api.from("v_channel_share_monthly").select("*").eq("org_code", orgCode)
      : api.from("v_channel_share_monthly_company").select("*");
    return q.gte("year_month", months[0]).lte("year_month", months[1]).order("year_month").order("channel_type");
  };
  const [cur, before, shares, targets, conns, orgs] = await Promise.all([
    fetchAll(kpiQuery(from, to)),
    fetchAll(kpiQuery(prev.from, prev.to)),
    fetchAll(shareQuery),
    fetchAll(() => {
      let q = api.from("v_target_vs_actual").select("*").gte("year_month", months[0]).lte("year_month", months[1]);
      if (orgCode) q = q.eq("org_code", orgCode);
      return q.order("target_month_key").order("org_key").order("metric");
    }),
    fetchAll(() => api.from("v_org_connections").select("*").order("org_key")),
    fetchAll(() => api.from("v_organizations").select("*").order("org_key")),
  ]);
  return { cur, before, shares, targets, conns, orgs, prev };
}

/** Friendly message for a PostgREST / database error on the dashboard. */
export function explainError(e) {
  const code = e?.code || "";
  if (code === "PGRST106") return "The api schema is not exposed in the Data API yet (decision D18).";
  if (code === "PGRST205" || code === "42P01") return "The reporting layer is not installed on this project yet (decisions D23 and D24).";
  if (code === "42501" || code === "PT403") return "Your account is not allowed to read this data.";
  return `The data could not be loaded (${e?.message || "unknown error"}).`;
}
