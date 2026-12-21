// The financial calculation layer for the screens: every financial measure OmniSpace shows is defined here once, and
// every screen summary (lib/kpiMath.js summarizeDailyKpis, lib/executive.js) goes through it. The database has the
// same definitions in reporting.v_daily_financials and api.financial_kpis_v1 (migration 57);
// scripts/test_finance.mjs and supabase/tests/m57_financial_kpis.sql check both against the same hand-worked fixture.
// Plain functions with no React or Supabase import, so node tests can load them.
//
// Definitions (specification section 2):
//   Gross Sales            = quantity × unit price of Completed order lines, before any deduction (VAT and shipping
//                            excluded)
//   Net Sales              = Gross Sales − Discounts − Returns (refunds, on the return day) − Sales Allowances,
//                            plus Super Admin net sales corrections. Allowances are recorded by no organization.
//   Other Operating Revenue= ordinary revenue outside product sales. Today the only stream is the shipping fees charged
//                            to customers, counted here when the organization's policy says so.
//   Total Revenue          = Net Sales + Other Operating Revenue (never Net Sales added to Total Revenue)
//   COGS                   = recorded unit cost × units sold, less the cost of returned units that went back to stock
//   Gross Profit           = revenue with a recorded direct cost − that cost. Revenue without a recorded cost
//                            (KpopHAVEN's products, every shipping fee) is left out of both sides and reported as cost
//                            coverage; nothing is assumed to cost zero.
//   Gross Profit Margin    = Gross Profit ÷ the revenue it was measured on × 100. With every product costed and no
//                            other operating revenue this is exactly Gross Profit ÷ Total Revenue × 100. Cost coverage
//                            = costed share of product net sales.
//   Net Sales Growth       = (current − previous) ÷ previous × 100, only for organizations whose data covers both
//                            periods in full
//   Average Order Value    = Net Sales of Completed orders on their order day (after discounts, before later
//                            returns) ÷ Completed orders: both sides counted on the same orders
//   Inventory Turnover     = COGS of the period ÷ average inventory value over the snapshot days in the period
//   Net Profit             = not calculated: no organization sends all operating expenses and taxes.
// Ratios are always worked out from summed amounts, never averaged across organizations or days.

// ---------------------------------------------------------------- policy: how each organization's data is treated
// Mirrors the seed of reporting.financial_policy (migration 57). The database copy wins when the screen can read it.
// sends: which inputs the organization's integration provides. A measure built on an input it does not send is
// "unavailable" for that organization, never zero.
export const DEFAULT_POLICY = Object.freeze({
  ZPU: {
    shipping_fee_treatment: "other_operating_revenue",
    prices_include_vat: false,
    sends: { returns: true, cost: true, expenses: true, allowances: false, other_revenue: false, inventory_cost: true },
  },
  PSG: {
    shipping_fee_treatment: "other_operating_revenue",
    prices_include_vat: false,
    sends: { returns: true, cost: true, expenses: false, allowances: false, other_revenue: false, inventory_cost: true },
  },
  KPOP: {
    shipping_fee_treatment: "other_operating_revenue",
    prices_include_vat: null, // the store sends no tax: unknown whether its prices include VAT
    sends: { returns: false, cost: false, expenses: false, allowances: false, other_revenue: false, inventory_cost: false },
  },
});

const FALLBACK_POLICY = {
  shipping_fee_treatment: "other_operating_revenue",
  prices_include_vat: null,
  sends: { returns: true, cost: true, expenses: false, allowances: false, other_revenue: false, inventory_cost: true },
};

// Rows of api.v_financial_policy (migration 57) → the same shape as DEFAULT_POLICY. Unknown rows keep the default.
export function policyFromRows(rows) {
  if (!Array.isArray(rows) || !rows.length) return DEFAULT_POLICY;
  const out = { ...DEFAULT_POLICY };
  for (const r of rows) {
    if (!r?.org_code) continue;
    out[r.org_code] = {
      shipping_fee_treatment: r.shipping_fee_treatment || "other_operating_revenue",
      prices_include_vat: r.prices_include_vat ?? null,
      sends: {
        returns: Boolean(r.sends_returns),
        cost: Boolean(r.sends_cost),
        expenses: Boolean(r.sends_expenses),
        allowances: Boolean(r.sends_allowances),
        other_revenue: Boolean(r.sends_other_revenue),
        inventory_cost: Boolean(r.sends_inventory_cost),
      },
    };
  }
  return out;
}

export const policyFor = (policy, code) => (policy || DEFAULT_POLICY)[code] || FALLBACK_POLICY;

const num = (v) => (v == null || v === "" ? 0 : Number(v));
const has = (v) => v !== null && v !== undefined && v !== "";

// One v_daily_kpis row, raw (migration 27/40 columns) or already passed through recognizedRows (lib/decision.js),
// in the layer's own terms. Never invents a value: missing cost stays null.
export function normalizeDailyRow(r) {
  const recognized = Object.prototype.hasOwnProperty.call(r, "net_sales_before_returns_php");
  const before = num(recognized ? r.net_sales_before_returns_php : r.net_sales_php);
  const refund = num(r.refund_php);
  const after = has(r.net_sales_after_returns_php) ? Number(r.net_sales_after_returns_php) : before - refund;
  // Cost side after returns where the database provides it (migration 40), else the order-day cost side.
  let cogs;
  let gp;
  let costed;
  if (recognized) {
    cogs = has(r.cogs_php) ? Number(r.cogs_php) : null;
    gp = has(r.gross_profit_php) ? Number(r.gross_profit_php) : null;
    costed = num(r.net_sales_costed_php);
  } else if (Object.prototype.hasOwnProperty.call(r, "gross_profit_after_returns_php")) {
    cogs = has(r.cogs_after_returns_php) ? Number(r.cogs_after_returns_php) : has(r.cogs_php) ? Number(r.cogs_php) : null;
    gp = has(r.gross_profit_after_returns_php) ? Number(r.gross_profit_after_returns_php) : null;
    costed = has(r.net_sales_costed_after_returns_php) ? Number(r.net_sales_costed_after_returns_php) : num(r.net_sales_costed_php);
  } else {
    cogs = has(r.cogs_php) ? Number(r.cogs_php) : null;
    gp = has(r.gross_profit_php) ? Number(r.gross_profit_php) : null;
    costed = num(r.net_sales_costed_php);
  }
  return {
    org_code: r.org_code,
    full_date: r.full_date,
    gross: num(r.gross_php),
    discount: num(r.discount_php),
    before,
    refund,
    after,
    shipping: num(r.shipping_php),
    tax: num(r.tax_php),
    total_collected: num(r.total_php),
    orders: num(r.orders),
    lines: num(r.lines),
    units: num(r.units),
    returned_units: num(r.returned_units),
    expenses: num(r.expenses_php),
    adjustment_entries: num(r.adjustment_entries),
    cogs,
    gp,
    costed,
    // before-returns cost columns, for screens that still label "before returns"
    costed_before: num(r.net_sales_costed_php),
    costed_lines: num(r.costed_lines),
  };
}

// Status of a measure across the organizations it covers: complete (every organization sends the input),
// partial (some do), unavailable (none do).
function coverageStatus(present, missing) {
  if (!present.length) return "unavailable";
  return missing.length ? "partial" : "complete";
}

const pct = (a, b) => (b > 0 ? (a * 100) / b : null);

// The financial totals of any set of daily rows (any organizations, any days). `policy` as DEFAULT_POLICY.
export function financialTotals(rows, policy = DEFAULT_POLICY) {
  const orgs = new Set();
  const t = {
    gross: 0, discount: 0, before: 0, refund: 0, after: 0, shipping: 0, other_revenue: 0, tax: 0, total_collected: 0,
    orders: 0, lines: 0, units: 0, returned_units: 0, expenses: 0, adjustment_entries: 0,
    cogs: 0, gp: 0, costed: 0, anyCost: false, costed_before: 0, costed_lines: 0,
    refundOrgs: new Set(), expenseOrgs: new Set(),
  };
  for (const raw of rows || []) {
    const r = normalizeDailyRow(raw);
    const p = policyFor(policy, r.org_code);
    orgs.add(r.org_code);
    t.gross += r.gross;
    t.discount += r.discount;
    t.before += r.before;
    t.after += p.sends.returns ? r.after : r.before; // a store that sends no returns: nothing is deducted (and flagged)
    if (p.sends.returns) {
      t.refund += r.refund;
      t.returned_units += r.returned_units;
      t.refundOrgs.add(r.org_code);
    }
    t.shipping += r.shipping;
    if (p.shipping_fee_treatment === "other_operating_revenue") t.other_revenue += r.shipping;
    t.tax += r.tax;
    t.total_collected += r.total_collected;
    t.orders += r.orders;
    t.lines += r.lines;
    t.units += r.units;
    if (p.sends.expenses) {
      t.expenses += r.expenses;
      t.expenseOrgs.add(r.org_code);
    }
    t.adjustment_entries += r.adjustment_entries;
    if (r.gp != null) {
      t.anyCost = true;
      t.gp += r.gp;
      t.cogs += r.cogs ?? 0;
      t.costed += r.costed;
    }
    t.costed_before += r.costed_before;
    t.costed_lines += r.costed_lines;
  }
  const codes = [...orgs].sort();
  const sendsAll = (k) => codes.filter((c) => policyFor(policy, c).sends[k]);
  const sendsNone = (k) => codes.filter((c) => !policyFor(policy, c).sends[k]);
  const returnsStatus = coverageStatus(sendsAll("returns"), sendsNone("returns"));
  const costStatus = coverageStatus(sendsAll("cost"), sendsNone("cost"));
  const expensesStatus = coverageStatus(sendsAll("expenses"), sendsNone("expenses"));

  const net_sales = t.after;
  const total_revenue = net_sales + t.other_revenue;
  const gross_profit = t.anyCost ? t.gp : null;
  // share of product net sales that carries a recorded cost (other operating revenue has no recorded direct cost and
  // is left out of the margin by definition, so it does not lower coverage)
  const cost_coverage_pct = net_sales > 0 ? Math.min(100, pct(t.costed, net_sales)) : null;
  const gross_margin_pct = t.anyCost && t.costed > 0 ? pct(t.gp, t.costed) : null;
  // adjustments: the part of net sales that is neither gross nor discount (Super Admin net sales corrections)
  const adjustments = round2(t.before - (t.gross - t.discount));

  return {
    organizations: codes,
    // the reconciliation, in order
    gross_sales_php: t.gross,
    discounts_php: t.discount,
    adjustments_php: adjustments,
    returns_php: returnsStatus === "unavailable" ? null : t.refund,
    allowances_php: null, // recorded by no organization (not in the integration contract)
    net_sales_php: net_sales,
    net_sales_before_returns_php: t.before,
    other_operating_revenue_php: t.other_revenue,
    shipping_fees_php: t.shipping,
    total_revenue_php: total_revenue,
    vat_collected_php: t.tax, // collected for the government: never revenue
    total_collected_php: t.total_collected,
    cogs_php: t.anyCost ? t.cogs : null,
    gross_profit_php: gross_profit,
    costed_revenue_php: t.costed,
    cost_coverage_pct,
    gross_margin_pct,
    completed_orders: t.orders,
    lines: t.lines,
    units: t.units,
    // AOV: order-day net sales of Completed orders ÷ those orders (same orders on both sides)
    avg_order_value_php: t.orders > 0 ? t.before / t.orders : null,
    returned_units: returnsStatus === "unavailable" ? null : t.returned_units,
    return_rate_pct: returnsStatus === "unavailable" ? null : pct(t.returned_units, t.units),
    operating_expenses_php: expensesStatus === "unavailable" ? null : t.expenses,
    net_profit_php: null,
    adjustment_entries: t.adjustment_entries,
    availability: {
      returns: { status: returnsStatus, missing: sendsNone("returns") },
      cost: { status: costStatus, missing: sendsNone("cost") },
      expenses: { status: expensesStatus, missing: sendsNone("expenses") },
      allowances: { status: "unavailable", missing: codes },
      net_profit: { status: "unavailable", missing: codes },
      vat: { unknown: codes.filter((c) => policyFor(policy, c).prices_include_vat == null) },
    },
    // kept for the screens that show figures before returns (OLAP, store tabs)
    _costed_before_php: t.costed_before,
    _costed_lines: t.costed_lines,
  };
}

function round2(v) {
  return Math.round(v * 100) / 100;
}

// ---------------------------------------------------------------- growth
// Change between two values, as a fraction (0.05 = +5%). Null when the previous value is not positive.
export function growth(current, previous) {
  if (current == null || previous == null) return null;
  return previous > 0 ? (current - previous) / previous : null;
}

// ---------------------------------------------------------------- inventory turnover
// snapshots: rows { org_code, full_date, inventory_value_php, products, costed_products } (api.v_inventory_daily).
// cogsByOrg: { org_code: cogs of the same period }. Average inventory per organization = mean of its daily snapshot
// values inside the period; consolidated turnover = Σ COGS ÷ Σ average inventory, over the organizations that have
// both. "partial" when snapshots cover under half of the period's days or under 95% of products carry a cost.
export function inventoryTurnover(snapshots, cogsByOrg, from, to, policy = DEFAULT_POLICY) {
  const days = Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86400000) + 1;
  const per = {};
  for (const s of snapshots || []) {
    if (s.full_date < from || s.full_date > to) continue;
    const o = (per[s.org_code] ||= { days: 0, value: 0, products: 0, costed: 0 });
    o.days += 1;
    o.value += num(s.inventory_value_php);
    o.products += num(s.products);
    o.costed += num(s.costed_products);
  }
  const byOrg = {};
  let sumCogs = 0;
  let sumAvg = 0;
  let anyPartial = false;
  for (const [code, cogs] of Object.entries(cogsByOrg || {})) {
    const o = per[code];
    const p = policyFor(policy, code);
    if (!o || !o.days || cogs == null || !p.sends.cost) {
      byOrg[code] = { value: null, status: "unavailable", reason: !p.sends.cost ? "no_cost" : !o ? "no_snapshot" : "no_cogs" };
      continue;
    }
    const avg = o.value / o.days;
    const costShare = o.products > 0 ? o.costed / o.products : 0;
    if (!(avg > 0)) {
      byOrg[code] = { value: null, status: "unavailable", reason: "no_inventory_value" };
      continue;
    }
    const partial = o.days < Math.ceil(days / 2) || costShare < 0.95;
    anyPartial ||= partial;
    byOrg[code] = {
      value: cogs / avg,
      status: partial ? "partial" : "complete",
      avg_inventory_php: avg,
      snapshot_days: o.days,
      period_days: days,
      cost_share: costShare,
    };
    sumCogs += cogs;
    sumAvg += avg;
  }
  const any = Object.values(byOrg).some((v) => v.value != null);
  const anyMissing = Object.values(byOrg).some((v) => v.value == null);
  return {
    value: any && sumAvg > 0 ? sumCogs / sumAvg : null,
    status: !any ? "unavailable" : anyPartial || anyMissing ? "partial" : "complete",
    byOrg,
  };
}

// ---------------------------------------------------------------- targets and thresholds
// Threshold kinds (reporting.kpi_threshold, migration 57):
//   attainment: success when value ≥ target × success, warning when ≥ target × warning (higher is better)
//   points:     success when value ≥ target + success, warning when ≥ target + warning (percentages and growth)
//   range:      success inside [low, high], warning inside [low × warning, high ÷ warning], failure outside
// Without a target (or range) the status is "no_target"; without a value it is "unavailable". Never a guess.
export const DEFAULT_THRESHOLDS = Object.freeze({
  total_revenue: { kind: "attainment", success: 1, warning: 0.9 },
  net_sales: { kind: "attainment", success: 1, warning: 0.9 },
  net_sales_growth_pct: { kind: "points", success: 0, warning: -5 },
  gross_margin_pct: { kind: "points", success: 0, warning: -2 },
  completed_orders: { kind: "attainment", success: 1, warning: 0.9 },
  avg_order_value: { kind: "attainment", success: 1, warning: 0.95 },
  inventory_turnover: { kind: "range", success: null, warning: 0.8 },
});

export function kpiStatus(value, target, threshold) {
  if (value == null || Number.isNaN(value)) return "unavailable";
  const th = threshold || {};
  if (th.kind === "range") {
    if (th.low == null || th.high == null) return "no_target";
    if (value >= th.low && value <= th.high) return "success";
    const w = th.warning ?? 0.8;
    if (value >= th.low * w && value <= th.high / w) return "warning";
    return "failure";
  }
  if (target == null) return "no_target";
  if (th.kind === "points") {
    if (value >= target + (th.success ?? 0)) return "success";
    if (value >= target + (th.warning ?? 0)) return "warning";
    return "failure";
  }
  if (!(target > 0)) return "no_target";
  if (value >= target * (th.success ?? 1)) return "success";
  if (value >= target * (th.warning ?? 0.9)) return "warning";
  return "failure";
}

// ---------------------------------------------------------------- the seven primary KPIs: meaning and response
// Possible causes are hypotheses to check, never findings. Department and follow-up KPI say who acts and how the
// result is checked.
export const PRIMARY_KPIS = Object.freeze([
  {
    code: "total_revenue",
    label: "Total revenue",
    unit: "money",
    formula: "Net sales + other operating revenue (shipping fees charged, by policy)",
    meaning: "All ordinary revenue the organizations earned in the period, after discounts and returns, without VAT.",
    causes: ["Lower demand or fewer orders", "Larger discounts or more returns", "An organization's data arriving late"],
    actions: ["Compare each organization's contribution with the previous period", "Check order volume and average order value", "Review discount and return levels"],
    department: "Finance",
    followUp: "net_sales",
  },
  {
    code: "net_sales",
    label: "Net sales",
    unit: "money",
    formula: "Gross sales − discounts − returns − sales allowances",
    meaning: "What product sales actually brought in after the deductions customers received.",
    causes: ["Fewer completed orders", "Deeper discounts", "More returns and refunds"],
    actions: ["Review demand by category", "Review discount policy and promotions", "Review the main return reasons"],
    department: "Sales",
    followUp: "net_sales_growth_pct",
  },
  {
    code: "net_sales_growth_pct",
    label: "Net sales growth",
    unit: "pct",
    formula: "(Current net sales − previous net sales) ÷ previous net sales × 100",
    meaning: "How fast product sales are growing against the same span before.",
    causes: ["Seasonal pattern", "A declining category or organization", "A strong previous period"],
    actions: ["Find the categories and organizations that fell", "Compare with the same period last year", "Plan promotions for weak categories"],
    department: "Sales",
    followUp: "net_sales",
  },
  {
    code: "gross_margin_pct",
    label: "Gross profit margin",
    unit: "pct",
    formula: "Gross profit ÷ revenue with a recorded cost × 100",
    meaning: "How much of each peso of revenue is left after the cost of the goods sold.",
    causes: ["Higher supplier costs", "Deeper discounts", "A shift toward low-margin products"],
    actions: ["Review pricing of low-margin products", "Review supplier costs", "Limit discounts on low-margin items"],
    department: "Finance",
    followUp: "gross_margin_pct",
  },
  {
    code: "completed_orders",
    label: "Completed orders",
    unit: "count",
    formula: "Distinct orders with status Completed",
    meaning: "How many orders were fulfilled and recognized as sales.",
    causes: ["Lower demand", "More cancellations", "Orders stuck in processing or delivery"],
    actions: ["Check cancellations and pending orders", "Check fulfillment delays", "Review demand by channel"],
    department: "Operations",
    followUp: "completed_orders",
  },
  {
    code: "avg_order_value",
    label: "Average order value",
    unit: "money",
    formula: "Net sales of completed orders (order day) ÷ completed orders",
    meaning: "How much a customer spends per completed order.",
    causes: ["Smaller baskets", "A shift to cheaper products", "Discount-driven orders"],
    actions: ["Offer bundles", "Promote cross-selling at checkout", "Review minimum spend for free shipping"],
    department: "Marketing",
    followUp: "avg_order_value",
  },
  {
    code: "inventory_turnover",
    label: "Inventory turnover",
    unit: "ratio",
    formula: "Cost of goods sold ÷ average inventory value (snapshot days in the period)",
    meaning: "How many times the stock on hand was sold through in the period.",
    causes: ["Overstocking", "Slow-moving products", "Stockouts limiting sales (when turnover is very high)"],
    actions: ["Review reorder quantities", "Clear slow-moving stock", "Review forecasting and replenishment"],
    department: "Operations",
    followUp: "inventory_turnover",
  },
]);

export const kpiDefinition = (code) => PRIMARY_KPIS.find((k) => k.code === code) || null;

// The seven KPIs for one scope (one organization or the group) from current and previous totals.
// comparable: whether the previous period is a fair comparison (lib/executive.js comparability).
// base: the current totals of the same organizations as prev (the group compares only organizations whose data
// covers both periods); values are always the full current totals, changes use base against prev.
export function primaryKpis(cur, prev, { comparable = true, turnover = null, targets = {}, thresholds = {}, targetBasis = {}, base = null } = {}) {
  const g = (a, b) => (comparable ? growth(a, b) : null);
  const b0 = base || cur;
  const values = {
    total_revenue: { value: cur.total_revenue_php, previous: prev?.total_revenue_php ?? null, change: g(b0.total_revenue_php, prev?.total_revenue_php) },
    net_sales: { value: cur.net_sales_php, previous: prev?.net_sales_php ?? null, change: g(b0.net_sales_php, prev?.net_sales_php) },
    net_sales_growth_pct: {
      value: comparable && prev ? (growth(b0.net_sales_php, prev.net_sales_php) ?? null) : null,
      previous: null,
      change: null,
    },
    gross_margin_pct: {
      value: cur.gross_margin_pct,
      previous: prev?.gross_margin_pct ?? null,
      change: comparable && b0.gross_margin_pct != null && prev?.gross_margin_pct != null ? (b0.gross_margin_pct - prev.gross_margin_pct) / 100 : null,
      changeIsPoints: true,
    },
    completed_orders: { value: cur.completed_orders, previous: prev?.completed_orders ?? null, change: g(b0.completed_orders, prev?.completed_orders) },
    avg_order_value: { value: cur.avg_order_value_php, previous: prev?.avg_order_value_php ?? null, change: g(b0.avg_order_value_php, prev?.avg_order_value_php) },
    inventory_turnover: { value: turnover?.value ?? null, previous: null, change: null },
  };
  if (values.net_sales_growth_pct.value != null) values.net_sales_growth_pct.value *= 100;
  const av = cur.availability || {};
  const statusOf = {
    total_revenue: av.returns?.status === "complete" ? "complete" : "partial",
    net_sales: av.returns?.status === "complete" ? "complete" : "partial",
    net_sales_growth_pct: values.net_sales_growth_pct.value == null ? "unavailable" : av.returns?.status === "complete" ? "complete" : "partial",
    gross_margin_pct: cur.gross_margin_pct == null ? "unavailable" : cur.cost_coverage_pct != null && cur.cost_coverage_pct >= 99.5 ? "complete" : "partial",
    completed_orders: "complete",
    avg_order_value: cur.avg_order_value_php == null ? "unavailable" : "complete",
    inventory_turnover: turnover?.status || "unavailable",
  };
  return PRIMARY_KPIS.map((d) => {
    const v = values[d.code];
    const target = targets[d.code] ?? null;
    const threshold = thresholds[d.code] || DEFAULT_THRESHOLDS[d.code];
    return {
      ...d,
      ...v,
      availability: statusOf[d.code],
      target,
      targetBasis: target == null ? null : targetBasis[d.code] || "approved",
      threshold,
      status: kpiStatus(v.value, target, threshold),
    };
  });
}

// ---------------------------------------------------------------- executive insights
// Rules with their limits in one place. Each insight states only what the numbers show (evidence) and lists causes
// as possibilities to check. Severity: high, medium, low.
export const INSIGHT_LIMITS = Object.freeze({
  marginDropPts: 1, // revenue up while margin fell by at least this many points
  revenueDropPct: 10, // an organization's revenue fell by at least this
  deductionSharePct: 10, // discounts + returns as a share of gross sales
  deductionRisePts: 2, // ... or up this many points on the previous period
  aovDropPct: 5, // orders up while AOV fell by at least this
  concentrationSharePct: 60, // one organization's share of group revenue
});

const fmtPct = (v, d = 1) => `${v >= 0 ? "+" : ""}${v.toFixed(d)}%`;
const peso = (v) => `₱${Math.round(v).toLocaleString("en-PH")}`;

// scopes: [{ code, name, cur, prev, comparable }] — one per organization (code = org_code) and optionally the group
// (code = "ALL"). cur/prev: financialTotals results. targets: [{ code, kpi, target, value, status }].
export function financialInsights(scopes, { targetsMissed = [] } = {}) {
  const out = [];
  const add = (x) => out.push({ verified: true, ...x });
  const orgScopes = scopes.filter((s) => s.code !== "ALL");
  for (const s of scopes) {
    const { cur, prev } = s;
    if (!cur) continue;
    const who = s.code === "ALL" ? "The group" : s.name;
    const ok = s.comparable && prev;
    const revG = ok ? growth(cur.total_revenue_php, prev.total_revenue_php) : null;
    const netG = ok ? growth(cur.net_sales_php, prev.net_sales_php) : null;
    const grossG = ok ? growth(cur.gross_sales_php, prev.gross_sales_php) : null;
    const ordersG = ok ? growth(cur.completed_orders, prev.completed_orders) : null;
    const aovG = ok ? growth(cur.avg_order_value_php, prev.avg_order_value_php) : null;

    if (revG != null && revG > 0 && cur.gross_margin_pct != null && prev.gross_margin_pct != null &&
        prev.gross_margin_pct - cur.gross_margin_pct >= INSIGHT_LIMITS.marginDropPts) {
      add({
        code: "revenue_up_margin_down", org: s.code, severity: "medium",
        title: `${who}: revenue grew but margin fell`,
        evidence: `Revenue ${fmtPct(revG * 100)}; gross margin ${prev.gross_margin_pct.toFixed(1)}% → ${cur.gross_margin_pct.toFixed(1)}%.`,
        impact: `At the previous margin, gross profit would be about ${peso(((prev.gross_margin_pct - cur.gross_margin_pct) / 100) * cur.costed_revenue_php)} higher.`,
        causes: ["Deeper discounts", "Higher product costs", "More sales of low-margin products"],
        action: "Review pricing, discounts and the product mix behind the growth.",
        department: "Finance", followUp: "gross_margin_pct",
      });
    }
    if (grossG != null && netG != null && grossG > 0 && netG < 0) {
      add({
        code: "gross_up_net_down", org: s.code, severity: "high",
        title: `${who}: gross sales grew but net sales fell`,
        evidence: `Gross sales ${fmtPct(grossG * 100)}, net sales ${fmtPct(netG * 100)}.`,
        impact: `Deductions took ${peso((cur.gross_sales_php - cur.net_sales_php) - (prev.gross_sales_php - prev.net_sales_php))} more than in the previous period.`,
        causes: ["Larger discounts", "More returns and refunds"],
        action: "Review discount approvals and the main return reasons.",
        department: "Sales", followUp: "net_sales",
      });
    }
    if (cur.gross_sales_php > 0) {
      const share = ((cur.discounts_php + (cur.returns_php ?? 0)) * 100) / cur.gross_sales_php;
      const prevShare = ok && prev.gross_sales_php > 0 ? ((prev.discounts_php + (prev.returns_php ?? 0)) * 100) / prev.gross_sales_php : null;
      if (share >= INSIGHT_LIMITS.deductionSharePct || (prevShare != null && share - prevShare >= INSIGHT_LIMITS.deductionRisePts && share >= 2)) {
        add({
          code: "excessive_deductions", org: s.code, severity: share >= 2 * INSIGHT_LIMITS.deductionSharePct ? "high" : "medium",
          title: `${who}: discounts and returns are high`,
          evidence: `Discounts and returns are ${share.toFixed(1)}% of gross sales${prevShare != null ? ` (previous period ${prevShare.toFixed(1)}%)` : ""}.`,
          impact: `${peso(cur.discounts_php + (cur.returns_php ?? 0))} deducted from gross sales.`,
          causes: ["Promotions running longer or deeper than planned", "Product quality or fit problems"],
          action: "Check promotion results and the main return reasons.",
          department: "Sales", followUp: "net_sales",
        });
      }
    }
    if (s.code !== "ALL" && revG != null && revG * 100 <= -INSIGHT_LIMITS.revenueDropPct) {
      add({
        code: "revenue_decline", org: s.code, severity: revG * 100 <= -2 * INSIGHT_LIMITS.revenueDropPct ? "high" : "medium",
        title: `${who}: revenue fell`,
        evidence: `Total revenue ${fmtPct(revG * 100)} (${peso(prev.total_revenue_php)} → ${peso(cur.total_revenue_php)}).`,
        impact: `${peso(prev.total_revenue_php - cur.total_revenue_php)} less revenue than in the previous period.`,
        causes: ["Lower demand", "Seasonal pattern", "Stock shortages on best sellers"],
        action: "Find the categories that fell and compare with the same period last year.",
        department: "Sales", followUp: "total_revenue",
      });
    }
    if (ordersG != null && aovG != null && ordersG > 0 && aovG * 100 <= -INSIGHT_LIMITS.aovDropPct) {
      add({
        code: "orders_up_aov_down", org: s.code, severity: "low",
        title: `${who}: more orders, smaller baskets`,
        evidence: `Completed orders ${fmtPct(ordersG * 100)}, average order value ${fmtPct(aovG * 100)}.`,
        impact: `Average order value ${peso(prev.avg_order_value_php)} → ${peso(cur.avg_order_value_php)}.`,
        causes: ["Customers buying cheaper products", "Discount-driven small orders"],
        action: "Try bundles and cross-selling to raise basket size.",
        department: "Marketing", followUp: "avg_order_value",
      });
    }
  }
  // Concentration: one organization carries most of the group's revenue.
  const total = orgScopes.reduce((a, s) => a + (s.cur?.total_revenue_php || 0), 0);
  if (orgScopes.length > 1 && total > 0) {
    const top = orgScopes.slice().sort((a, b) => (b.cur?.total_revenue_php || 0) - (a.cur?.total_revenue_php || 0))[0];
    const share = ((top.cur?.total_revenue_php || 0) * 100) / total;
    if (share >= INSIGHT_LIMITS.concentrationSharePct) {
      add({
        code: "revenue_concentration", org: top.code, severity: share >= 80 ? "high" : "medium",
        title: `${top.name} carries ${share.toFixed(0)}% of group revenue`,
        evidence: `${peso(top.cur.total_revenue_php)} of ${peso(total)} total revenue.`,
        impact: "A fall at this one organization moves the whole group.",
        causes: ["Differences in size and market between the organizations"],
        action: "Set growth targets for the smaller organizations and watch this one closely.",
        department: "Executive", followUp: "total_revenue",
      });
    }
  }
  for (const m of targetsMissed) {
    add({
      code: "missed_target", org: m.code, severity: m.status === "failure" ? "high" : "medium",
      title: `${m.name}: ${m.label.toLowerCase()} is below target`,
      evidence: m.evidence,
      impact: m.impact || null,
      causes: kpiDefinition(m.kpi)?.causes || [],
      action: kpiDefinition(m.kpi)?.actions?.[0] || "Review the drivers of this KPI.",
      department: kpiDefinition(m.kpi)?.department || "Finance", followUp: m.kpi,
    });
  }
  // Incomplete data that changes what the executive reads.
  for (const s of orgScopes) {
    const av = s.cur?.availability;
    if (!av || !(s.cur.net_sales_php > 0)) continue;
    const gaps = [];
    if (av.cost.status === "unavailable") gaps.push("product costs");
    if (av.returns.status === "unavailable") gaps.push("returns");
    if (!gaps.length) continue;
    add({
      code: "incomplete_data", org: s.code, severity: "low",
      title: `${s.name} sends no ${gaps.join(" or ")}`,
      evidence: `${peso(s.cur.total_revenue_php)} of revenue has ${gaps.includes("product costs") ? "no gross profit" : "no return deductions"} behind it.`,
      impact: gaps.includes("product costs") ? "Group gross profit and margin leave this revenue out." : "Its net sales may be overstated by refunds the store does not send.",
      causes: ["The organization's system does not record or send these fields"],
      action: "Ask the organization to add the missing fields to its OmniSpace integration.",
      department: "Super Admin", followUp: "gross_margin_pct",
    });
  }
  const order = { high: 0, medium: 1, low: 2 };
  return out.sort((a, b) => order[a.severity] - order[b.severity]);
}

// One daily row for a per-day chart: Total Revenue added under the policy, and refunds and expenses null (a gap in
// the chart) for an organization that does not send them, never a line at zero.
export function financialDailyRow(r, policy = DEFAULT_POLICY) {
  const p = policyFor(policy, r.org_code);
  const net = Number(r.net_sales_php || 0);
  return {
    ...r,
    revenue_php: net + (p.shipping_fee_treatment === "other_operating_revenue" ? Number(r.shipping_php || 0) : 0),
    refund_php: p.sends.returns ? r.refund_php : null,
    expenses_php: p.sends.expenses ? r.expenses_php : null,
  };
}
