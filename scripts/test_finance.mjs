// Tests for the financial calculation layer (lib/finance.js) and the screen summary built on it (lib/kpiMath.js).
// No database, no browser:   node scripts/test_finance.mjs
//
// The fixture is the one in supabase/tests/m57_financial_kpis.sql, as rows of api.v_daily_kpis, so the screens and
// the database are checked against the same hand-worked numbers (see the comment at the top of that file).

import {
  DEFAULT_POLICY,
  financialTotals,
  financialInsights,
  growth,
  inventoryTurnover,
  kpiStatus,
  policyFromRows,
  primaryKpis,
  PRIMARY_KPIS,
} from "../lib/finance.js";
import { summarizeDailyKpis } from "../lib/kpiMath.js";
import { recognizedRows } from "../lib/decision.js";
import { executiveFinance, periodTargets, thresholdsFor } from "../lib/executive.js";
import { financialDailyRow } from "../lib/finance.js";

let passed = 0;
let failed = 0;
function check(cond, msg) {
  if (cond) {
    passed += 1;
    console.log(`PASS  ${msg}`);
  } else {
    failed += 1;
    console.log(`FAIL  ${msg}`);
  }
}
const near = (a, b, eps = 0.005) => a != null && b != null && Math.abs(a - b) < eps;

// A v_daily_kpis row as migration 40 returns it (with the after-returns columns).
function day(org_code, full_date, o) {
  const orders = o.orders || 0;
  const gross = o.gross || 0;
  const disc = o.disc || 0;
  const net = gross - disc;
  const refund = o.refund || 0;
  const hasCost = o.cogs != null;
  const reversal = o.reversal || 0;
  const withCost = o.returnedWithCost || 0;
  return {
    org_code, full_date, orders, lines: orders, units: orders + (o.extraUnits || 0),
    gross_php: gross, discount_php: disc, net_sales_php: net, tax_php: o.tax || 0, shipping_php: o.ship || 0,
    total_php: net + (o.tax || 0) + (o.ship || 0), costed_lines: hasCost ? orders : 0, net_sales_costed_php: hasCost ? o.costed : 0,
    cogs_php: hasCost ? o.cogs : null, gross_profit_php: hasCost ? o.gp : null,
    returned_units: o.returnedUnits || 0, refund_php: refund, tax_refunded_php: 0, expenses_php: o.expenses || 0, adjustment_entries: 0,
    net_sales_after_returns_php: net - refund,
    cost_reversal_php: reversal,
    cogs_after_returns_php: hasCost || withCost > 0 ? (hasCost ? o.cogs : 0) - reversal : null,
    gross_profit_after_returns_php: hasCost || withCost > 0 ? (hasCost ? o.gp : 0) - refund + reversal : null,
    net_sales_costed_after_returns_php: (hasCost ? o.costed : 0) - refund,
    returned_units_without_cost: 0,
  };
}

const CURRENT = [
  day("PSG", "2026-11-10", { orders: 4, gross: 10000, disc: 1000, tax: 1080, ship: 200, costed: 8000, cogs: 5000, gp: 3000 }),
  day("PSG", "2026-11-20", { refund: 900, reversal: 500, returnedWithCost: 2, returnedUnits: 2 }),
  day("ZPU", "2026-11-15", { orders: 2, gross: 50000, tax: 6000, costed: 50000, cogs: 40000, gp: 10000, expenses: 3000 }),
  day("KPOP", "2026-11-12", { orders: 3, gross: 3000, disc: 300, ship: 150 }),
];
const PREVIOUS = [
  day("PSG", "2026-10-15", { orders: 2, gross: 8000, tax: 960, ship: 100, costed: 8000, cogs: 4000, gp: 4000 }),
  day("ZPU", "2026-10-20", { orders: 1, gross: 40000, tax: 4800, costed: 40000, cogs: 30000, gp: 10000 }),
  day("KPOP", "2026-10-05", { orders: 1, gross: 1000, ship: 50 }),
];

// ---------------------------------------------------------------- A. the reconciliation and the seven KPIs
const cur = financialTotals(CURRENT);
const prev = financialTotals(PREVIOUS);
check(cur.gross_sales_php === 63000 && cur.discounts_php === 1300, "gross sales 63,000 and discounts 1,300");
check(cur.returns_php === 900, "returns 900: PSG's only (KpopHAVEN sends none)");
check(cur.net_sales_php === 60800, "net sales = gross − discounts − returns = 60,800");
check(cur.gross_sales_php - cur.discounts_php - cur.returns_php + cur.adjustments_php === cur.net_sales_php, "the reconciliation adds up");
check(cur.other_operating_revenue_php === 350 && cur.total_revenue_php === 61150, "total revenue = net sales + shipping fees charged = 61,150");
check(cur.vat_collected_php === 7080 && cur.total_revenue_php < cur.total_collected_php, "VAT is collected but never revenue");
check(cur.cogs_php === 44500 && cur.gross_profit_php === 12600, "COGS 44,500 and gross profit 12,600 after returns");
check(cur.costed_revenue_php === 57100 && near(cur.gross_margin_pct, 22.0665, 0.001), "margin 12,600 ÷ 57,100 = 22.07%");
check(near(cur.cost_coverage_pct, 93.914, 0.001), "cost coverage 57,100 ÷ 60,800 = 93.9% of net sales");
check(cur.completed_orders === 9 && near(cur.avg_order_value_php, 6855.556, 0.001), "AOV = order-day net 61,700 ÷ 9 orders");
check(cur.allowances_php === null && cur.net_profit_php === null, "allowances and net profit are unavailable, not zero");
check(cur.availability.returns.status === "partial" && cur.availability.returns.missing.join() === "KPOP", "returns marked partial: KpopHAVEN missing");
check(cur.availability.cost.status === "partial" && cur.availability.vat.unknown.join() === "KPOP", "cost partial; KpopHAVEN VAT unknown");
check(cur.operating_expenses_php === 3000 && cur.availability.expenses.status === "partial", "expenses only from ZPU, marked partial");
check(prev.net_sales_php === 49000 && prev.total_revenue_php === 49150 && near(prev.gross_margin_pct, 29.1667, 0.001) && prev.avg_order_value_php === 12250,
  "previous period: net 49,000, revenue 49,150, margin 29.17%, AOV 12,250");
check(near(growth(cur.net_sales_php, prev.net_sales_php) * 100, 24.0816, 0.001), "net sales growth 24.08%");
check(near(growth(cur.total_revenue_php, prev.total_revenue_php) * 100, 24.415, 0.001), "revenue growth 24.42%");
check(growth(10, 0) === null && growth(null, 5) === null, "growth from zero or missing is unavailable");

const kpop = financialTotals(CURRENT.filter((r) => r.org_code === "KPOP"));
check(kpop.returns_php === null && kpop.return_rate_pct === null && kpop.gross_margin_pct === null && kpop.gross_profit_php === null,
  "KpopHAVEN alone: refunds, return rate and margin are N/A, never ₱0 or 0%");
check(kpop.net_sales_php === 2700 && kpop.total_revenue_php === 2850, "KpopHAVEN: net 2,700, revenue 2,850");
const psg = financialTotals(CURRENT.filter((r) => r.org_code === "PSG"));
check(psg.net_sales_php === 8100 && near(psg.gross_margin_pct, 36.62, 0.005), "PSG: net 8,100; margin 2,600 ÷ 7,100 = 36.62%");
// consolidation: totals of the parts are the total of the whole, and the margin is never an average of margins
const parts = ["PSG", "ZPU", "KPOP"].map((c) => financialTotals(CURRENT.filter((r) => r.org_code === c)));
check(parts.reduce((a, p) => a + p.total_revenue_php, 0) === cur.total_revenue_php, "organization revenues add up to the group");
const avgOfMargins = parts.filter((p) => p.gross_margin_pct != null).reduce((a, p, _, l) => a + p.gross_margin_pct / l.length, 0);
check(!near(avgOfMargins, cur.gross_margin_pct, 0.5), "group margin is from sums, not the average of organization margins");

// screens: summarizeDailyKpis gives the same numbers, raw rows or rows passed through recognizedRows
const s1 = summarizeDailyKpis(CURRENT);
const s2 = summarizeDailyKpis(recognizedRows(CURRENT).rows);
for (const k of ["net_sales_php", "revenue_php", "gross_profit_php", "gross_margin_pct", "avg_order_value_php", "refund_php", "cost_coverage_pct"]) {
  check(near(s1[k], s2[k], 0.0001) || (s1[k] === null && s2[k] === null), `summary ${k} is the same before and after recognizedRows`);
}
check(s1.revenue_php === 61150 && s1.net_sales_php === 60800 && s1.gross_php === 63000, "summary: total sales 63,000, net sales 60,800, revenue 61,150");
check(summarizeDailyKpis(CURRENT.filter((r) => r.org_code === "KPOP")).refund_php === null, "summary: KpopHAVEN refunds N/A");
check(summarizeDailyKpis(CURRENT).operating_profit_php === null, "operating profit needs expenses from every organization");
check(summarizeDailyKpis(CURRENT.filter((r) => r.org_code === "ZPU")).operating_profit_php === 7000, "ZPU operating profit 10,000 − 3,000");

// policy: shipping excluded, or a store that starts sending returns
const noShip = policyFromRows([{ org_code: "PSG", shipping_fee_treatment: "excluded", sends_returns: true, sends_cost: true }]);
check(financialTotals(CURRENT, noShip).total_revenue_php === 61150 - 200, "a policy that excludes shipping takes it out of revenue");
check(DEFAULT_POLICY.KPOP.sends.returns === false && DEFAULT_POLICY.ZPU.sends.expenses === true, "default policy matches the database seed");

// ---------------------------------------------------------------- B. inventory turnover
const snaps = [
  { org_code: "ZPU", full_date: "2026-11-01", inventory_value_php: 100000, products: 1, costed_products: 1 },
  { org_code: "ZPU", full_date: "2026-11-30", inventory_value_php: 60000, products: 1, costed_products: 1 },
  { org_code: "PSG", full_date: "2026-11-15", inventory_value_php: 30000, products: 2, costed_products: 1 },
  { org_code: "ZPU", full_date: "2026-12-05", inventory_value_php: 999999, products: 1, costed_products: 1 },
];
const cogsByOrg = Object.fromEntries(parts.map((p) => [p.organizations[0], p.cogs_php]));
const t = inventoryTurnover(snaps, cogsByOrg, "2026-11-01", "2026-11-30");
check(t.byOrg.ZPU.value === 0.5 && t.byOrg.ZPU.status === "partial", "ZPU turnover 40,000 ÷ 80,000 = 0.5, partial (2 of 30 days)");
check(t.byOrg.PSG.value === 0.15 && t.byOrg.PSG.status === "partial", "PSG turnover 0.15, partial (half the products costed)");
check(t.byOrg.KPOP.value === null && t.byOrg.KPOP.reason === "no_cost", "KpopHAVEN turnover unavailable (no cost)");
check(near(t.value, 0.4045, 0.0001) && t.status === "partial", "group turnover 44,500 ÷ 110,000 = 0.405");
check(inventoryTurnover([], { ZPU: 100 }, "2026-11-01", "2026-11-30").value === null, "no snapshot: N/A, not zero");

// ---------------------------------------------------------------- C. targets, thresholds and status
check(kpiStatus(50000, 60000, { kind: "attainment", success: 1, warning: 0.9 }) === "failure", "83% of target fails");
check(kpiStatus(8100, 9000, { kind: "attainment", success: 1, warning: 0.9 }) === "warning", "90% of target is a warning");
check(kpiStatus(61150, 60000, { kind: "attainment", success: 1, warning: 0.9 }) === "success", "over target succeeds");
check(kpiStatus(22.07, 25, { kind: "points", success: 0, warning: -2 }) === "failure", "margin 22.07 vs 25 (warning from 23) fails");
check(kpiStatus(24, 25, { kind: "points", success: 0, warning: -2 }) === "warning", "margin 24 vs 25 is a warning");
check(kpiStatus(0.5, null, { kind: "range", low: 0.4, high: 1, warning: 0.8 }) === "success", "turnover inside its range");
check(kpiStatus(0.35, null, { kind: "range", low: 0.4, high: 1, warning: 0.8 }) === "warning", "turnover just under its range");
check(kpiStatus(0.5, null, { kind: "range", warning: 0.8 }) === "no_target", "no approved range: no status");
check(kpiStatus(100, null, { kind: "attainment" }) === "no_target" && kpiStatus(null, 100, { kind: "attainment" }) === "unavailable",
  "no target or no value is never a failure");

const k7 = primaryKpis(cur, prev, { comparable: true, turnover: t, targets: { total_revenue: 60000, gross_margin_pct: 25 } });
check(k7.length === 7 && k7.map((k) => k.code).join() === PRIMARY_KPIS.map((k) => k.code).join(), "seven primary KPIs in order");
const by = Object.fromEntries(k7.map((k) => [k.code, k]));
check(by.total_revenue.status === "success" && by.gross_margin_pct.status === "failure" && by.completed_orders.status === "no_target",
  "statuses from targets and default thresholds");
check(near(by.net_sales_growth_pct.value, 24.08, 0.005) && by.net_sales.availability === "partial", "growth 24.08%; net sales partial (KpopHAVEN returns)");
check(near(by.gross_margin_pct.change, -0.071, 0.001) && by.gross_margin_pct.changeIsPoints, "margin change in points: −7.1");
check(by.inventory_turnover.availability === "partial" && near(by.inventory_turnover.value, 0.4045, 0.0001), "turnover KPI carries its availability");
for (const k of k7) check(k.meaning && k.causes.length && k.actions.length && k.department && k.followUp, `${k.label}: meaning, causes, actions, owner, follow-up`);
const notCompared = primaryKpis(cur, prev, { comparable: false });
check(notCompared.every((k) => k.change == null) && notCompared.find((k) => k.code === "net_sales_growth_pct").value === null,
  "a period that cannot be compared shows no change or growth");

// ---------------------------------------------------------------- D. insights
const scopes = [
  { code: "ALL", name: "The group", cur, prev, comparable: true },
  ...["PSG", "ZPU", "KPOP"].map((c) => ({
    code: c, name: c, comparable: true,
    cur: financialTotals(CURRENT.filter((r) => r.org_code === c)),
    prev: financialTotals(PREVIOUS.filter((r) => r.org_code === c)),
  })),
];
const ins = financialInsights(scopes, {
  targetsMissed: [{ code: "ZPU", name: "ZPU", kpi: "net_sales", label: "Net sales", status: "failure", evidence: "₱50,000 of a ₱60,000 target (83%)." }],
});
const has = (code, org) => ins.some((i) => i.code === code && (!org || i.org === org));
check(has("revenue_up_margin_down", "ALL"), "insight: group revenue grew while margin fell");
check(has("orders_up_aov_down", "ALL"), "insight: more orders, smaller baskets");
check(has("revenue_concentration", "ZPU") && ins.find((i) => i.code === "revenue_concentration").severity === "high", "insight: ZPU carries 82% of revenue");
check(has("incomplete_data", "KPOP"), "insight: KpopHAVEN sends no costs or returns");
check(has("missed_target", "ZPU"), "insight: ZPU missed its net sales target");
check(has("excessive_deductions", "PSG"), "insight: PSG discounts and returns are 19% of gross sales");
check(!has("revenue_decline"), "no decline insight when revenue grew");
check(ins.every((i) => i.evidence && i.causes && i.action && i.department && i.followUp && i.severity && i.verified === true),
  "every insight has evidence, possible causes, action, department, follow-up KPI and severity");
check(ins[0].severity === "high", "most serious first");
const fall = financialInsights([{ code: "PSG", name: "PSG", comparable: true, cur: financialTotals([day("PSG", "2026-11-03", { orders: 1, gross: 4000 })]), prev: financialTotals(PREVIOUS.slice(0, 1)) }]);
check(fall.some((i) => i.code === "revenue_decline"), "insight: an organization's revenue fell");
check(financialInsights([{ code: "PSG", name: "PSG", comparable: false, cur: psg, prev: financialTotals(PREVIOUS.slice(0, 1)) }])
  .every((i) => !["revenue_up_margin_down", "revenue_decline", "orders_up_aov_down"].includes(i.code)), "no growth insight without a fair comparison");

// ---------------------------------------------------------------- E. the Executive Dashboard wiring
const nov = { from: "2026-11-01", to: "2026-11-30", prevFrom: "2026-10-02", prevTo: "2026-10-31" };
const kt = [
  { scope: "ZPU", kpi_code: "net_sales", target_month: "2026-11-01", target_value: 60000 },
  { scope: "ALL", kpi_code: "total_revenue", target_month: "2026-11-01", target_value: 60000 },
  { scope: "ALL", kpi_code: "gross_margin_pct", target_month: "2026-11-01", target_value: 25 },
];
const half = periodTargets(kt, [], "ZPU", { from: "2026-11-01", to: "2026-11-15" });
check(half.targets.net_sales === 30000, "additive targets are prorated by days (half of November = 30,000)");
const twoMonths = periodTargets(kt, [], "ZPU", { from: "2026-11-01", to: "2026-12-31" });
check(twoMonths.targets.net_sales === undefined, "no target when a month of the period has none");
const st = periodTargets([], [{ org_code: "PSG", metric: "net_sales", year_month: "2026-11", target_amount_php: 9000 }], "PSG", nov);
check(st.targets.net_sales === 9000 && st.basis.net_sales === "organization", "net sales fall back to the organization's own target, marked");
const th = thresholdsFor([{ scope: "*", kpi_code: "inventory_turnover", kind: "range", warning_value: 0.8 },
  { scope: "ZPU", kpi_code: "inventory_turnover", kind: "range", warning_value: 0.8, range_low: 0.4, range_high: 1 }], "ZPU");
check(th.inventory_turnover.low === 0.4 && thresholdsFor([], "PSG").net_sales.kind === "attainment", "thresholds: own row, else default");
const ef = executiveFinance(
  { dailyKpis: [...CURRENT, ...PREVIOUS], kpiTargets: kt, kpiThresholds: [], inventoryDaily: snaps, targets: [] },
  nov, ["KPOP", "PSG", "ZPU"], { PSG: "ProSportsGear", ZPU: "ZPU Computers", KPOP: "KpopHAVEN" },
);
const g = Object.fromEntries(ef.kpis.map((x) => [x.code, x]));
check(g.total_revenue.value === 61150 && g.total_revenue.status === "success", "dashboard: group revenue 61,150 meets its target");
check(near(g.net_sales_growth_pct.value, 24.08, 0.005), "dashboard: growth 24.08% over the compared organizations");
check(ef.orgs.ZPU.find((x) => x.code === "net_sales").status === "failure", "dashboard: ZPU below its net sales target");
check(near(g.inventory_turnover.value, 0.4045, 0.0001), "dashboard: turnover from the daily stock values");
check(ef.insights.some((i) => i.code === "missed_target" && i.org === "ZPU"), "dashboard: the missed target becomes an insight");
const onlyZpu = executiveFinance({ dailyKpis: [...CURRENT, ...PREVIOUS] }, nov, ["ZPU"], {});
const og = Object.fromEntries(onlyZpu.kpis.map((x) => [x.code, x]));
check(og.total_revenue.value === 61150 && near(og.net_sales_growth_pct.value, 25, 0.0001), "growth uses compared organizations only (ZPU 40,000 → 50,000)");
check(og.inventory_turnover.value === null, "no stock history (database update 57 not applied): turnover N/A");
check(executiveFinance({ dailyKpis: CURRENT }, { ...nov, noPrevious: true }, [], {}).kpis.every((x) => x.change == null), "all time: nothing compared");
const fr = financialDailyRow(CURRENT[3]);
check(fr.revenue_php === 2850 && fr.refund_php === null && fr.expenses_php === null, "chart rows: KpopHAVEN refunds and expenses are gaps, not zero");

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
