// Daily KPI roll-ups shared by the dashboards. Plain functions with no Supabase import, so node tests can load them.

// Roll up daily KPI rows (reporting.v_daily_kpis) over a subset of orgs/dates without fabricating missing cost.
// Follows amendment A1: gross_margin_pct and cost_coverage_pct are recomputed from sums, never averaged.
export function summarizeDailyKpis(rows) {
  let orders = 0;
  let lines = 0;
  let units = 0;
  let gross_php = 0;
  let discount_php = 0;
  let net_sales_php = 0;
  let tax_php = 0;
  let shipping_php = 0;
  let total_php = 0;
  let costed_lines = 0;
  let net_sales_costed_php = 0;
  let cogsSum = 0;
  let gpSum = 0;
  let hasAnyCost = false;
  let returned_units = 0;
  let refund_php = 0;
  let expenses_php = 0;
  let adjustment_entries = 0;

  for (const r of rows || []) {
    orders += Number(r.orders || 0);
    lines += Number(r.lines || 0);
    units += Number(r.units || 0);
    gross_php += Number(r.gross_php || 0);
    discount_php += Number(r.discount_php || 0);
    net_sales_php += Number(r.net_sales_php || 0);
    tax_php += Number(r.tax_php || 0);
    shipping_php += Number(r.shipping_php || 0);
    total_php += Number(r.total_php || 0);
    costed_lines += Number(r.costed_lines || 0);
    net_sales_costed_php += Number(r.net_sales_costed_php || 0);
    if (r.cogs_php != null) {
      hasAnyCost = true;
      cogsSum += Number(r.cogs_php);
    }
    if (r.gross_profit_php != null) {
      hasAnyCost = true;
      gpSum += Number(r.gross_profit_php);
    }
    returned_units += Number(r.returned_units || 0);
    refund_php += Number(r.refund_php || 0);
    expenses_php += Number(r.expenses_php || 0);
    adjustment_entries += Number(r.adjustment_entries || 0);
  }

  const cogs_php = hasAnyCost ? cogsSum : null;
  const gross_profit_php = hasAnyCost ? gpSum : null;
  const cost_coverage_pct = net_sales_php > 0 ? (net_sales_costed_php * 100) / net_sales_php : null;
  const gross_margin_pct =
    hasAnyCost && net_sales_costed_php > 0 ? (gpSum * 100) / net_sales_costed_php : null;
  const operating_profit_php = hasAnyCost ? gpSum - expenses_php : null;
  const avg_order_value_php = orders > 0 ? net_sales_php / orders : null;
  const return_rate_pct = units > 0 ? (returned_units * 100) / units : null;
  // Total sales and revenue (definitions chosen with the user, Dec 2026):
  // - total sales = gross sales: quantity × price of every completed sale, before discounts and returns (gross_php);
  // - revenue = net sales plus the shipping fees charged to customers. It leaves out the sales tax collected, which is
  //   passed on to the government. On the dashboards net sales are after returns, so revenue is too.
  const revenue_php = net_sales_php + shipping_php;

  return {
    orders,
    lines,
    units,
    gross_php,
    discount_php,
    net_sales_php,
    tax_php,
    shipping_php,
    total_php,
    revenue_php,
    costed_lines,
    net_sales_costed_php,
    cost_coverage_pct,
    cogs_php,
    gross_profit_php,
    gross_margin_pct,
    returned_units,
    refund_php,
    expenses_php,
    operating_profit_php,
    avg_order_value_php,
    return_rate_pct,
    adjustment_entries,
  };
}

export function groupDailyTrend(rows) {
  const byDate = new Map();
  for (const r of rows || []) {
    const d = r.full_date;
    if (!d) continue;
    const prev = byDate.get(d) || { date: d, net_sales_php: 0, orders: 0, expenses_php: 0, refund_php: 0 };
    prev.net_sales_php += Number(r.net_sales_php || 0);
    prev.orders += Number(r.orders || 0);
    prev.expenses_php += Number(r.expenses_php || 0);
    prev.refund_php += Number(r.refund_php || 0);
    byDate.set(d, prev);
  }
  return [...byDate.values()].sort((a, b) => a.date.localeCompare(b.date));
}

const daysInMonth = (ym) => {
  const [y, m] = ym.split("-").map(Number);
  return new Date(Date.UTC(y, m, 0)).getUTCDate();
};

// Where a monthly target stands. A month that is not over yet is "in progress": its attainment so far is compared
// with the share of the month that has data (pace), never shown as a low final score. A month with no sales data
// at all reads "no data", not 0%.
// t: a v_target_vs_actual row; today and lastDataDay: 'YYYY-MM-DD' (lastDataDay = the store's newest sales day).
export function targetStatus(t, today, lastDataDay = null) {
  const ym = t.year_month;
  const target = Number(t.target_amount_php || 0);
  const actual = t.actual == null ? null : Number(t.actual);
  const monthEnd = `${ym}-${String(daysInMonth(ym)).padStart(2, "0")}`;
  const yesterday = (() => {
    const d = new Date(`${today}T00:00:00Z`);
    d.setUTCDate(d.getUTCDate() - 1);
    return d.toISOString().slice(0, 10);
  })();
  const covered = [yesterday, lastDataDay || yesterday, monthEnd].sort()[0];
  const daysCovered = covered < `${ym}-01` ? 0 : Number(covered.slice(8, 10));
  const attainment = target > 0 && actual != null ? actual / target : null;
  if (monthEnd <= yesterday && (lastDataDay == null || lastDataDay >= monthEnd)) {
    return { state: "done", attainment, pace: null, daysCovered, daysInMonth: daysInMonth(ym) };
  }
  if (!daysCovered || !actual) return { state: "no_data", attainment: null, pace: null, daysCovered, daysInMonth: daysInMonth(ym) };
  const expected = (target * daysCovered) / daysInMonth(ym);
  return { state: "in_progress", attainment, pace: expected > 0 ? actual / expected : null, daysCovered, daysInMonth: daysInMonth(ym) };
}
