// Daily KPI roll-ups shared by the dashboards. Plain functions with no Supabase import, so node tests can load them.

import { DEFAULT_POLICY, financialTotals } from "./finance.js";

// Roll up daily KPI rows (reporting.v_daily_kpis, raw or passed through recognizedRows) over any organizations and
// days. Every figure comes from the financial calculation layer (lib/finance.js), so all screens agree:
// - total sales (gross_php) = gross sales, before discounts and returns;
// - net_sales_php = gross sales − discounts − returns (refunds on the return day) for organizations that send returns;
// - revenue_php = Total Revenue = net sales + other operating revenue (shipping fees charged, by each organization's
//   policy). The VAT collected is never revenue;
// - gross margin = gross profit ÷ the revenue that has a recorded cost (amendment A1); cost_coverage_pct says how much
//   of total revenue that is;
// - average order value = order-day net sales of completed orders ÷ completed orders (same orders on both sides);
// - refunds, return rate and expenses are null (not zero) when no organization in the rows sends them.
export function summarizeDailyKpis(rows, policy = DEFAULT_POLICY) {
  const f = financialTotals(rows, policy);
  const operating_profit_php =
    f.gross_profit_php != null && f.operating_expenses_php != null && f.availability.expenses.status === "complete"
      ? f.gross_profit_php - f.operating_expenses_php
      : null;
  return {
    orders: f.completed_orders,
    lines: f.lines,
    units: f.units,
    gross_php: f.gross_sales_php,
    discount_php: f.discounts_php,
    net_sales_php: f.net_sales_php,
    net_sales_before_returns_php: f.net_sales_before_returns_php,
    tax_php: f.vat_collected_php,
    shipping_php: f.shipping_fees_php,
    other_revenue_php: f.other_operating_revenue_php,
    total_php: f.total_collected_php,
    revenue_php: f.total_revenue_php,
    costed_lines: f._costed_lines,
    net_sales_costed_php: f.costed_revenue_php,
    cost_coverage_pct: f.cost_coverage_pct,
    cogs_php: f.cogs_php,
    gross_profit_php: f.gross_profit_php,
    gross_margin_pct: f.gross_margin_pct,
    returned_units: f.returned_units,
    refund_php: f.returns_php,
    expenses_php: f.operating_expenses_php,
    operating_profit_php,
    avg_order_value_php: f.avg_order_value_php,
    return_rate_pct: f.return_rate_pct,
    adjustment_entries: f.adjustment_entries,
    finance: f,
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
