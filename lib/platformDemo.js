// DEMO DATA ONLY. Mirrors the central Supabase `api.*` views/RPCs in the browser so every screen
// can be reviewed and exercised before M4-M6 are applied live (D23-D25) or `api` is exposed (D18).
// Sales metrics derive from `generateDemoLines` in `lib/olapDemo.js` so numbers stay consistent with OLAP Explorer.

import { addDays, manilaToday } from "./olap";
import { generateDemoLines } from "./olapDemo";

const ORG_META = [
  {
    org_key: 1,
    org_code: "PSG",
    org_name: "ProSportsGear PH",
    industry: "Sporting Goods & Apparel",
    hq_city: "Bacolod City",
    is_active: true,
    registry_status: "provisional",
    registry_note: "Organization code provisionally approved (REVIEWED_FILE_STATUS.md item 8).",
  },
  {
    org_key: 2,
    org_code: "KPOP",
    org_name: "KpopHAVEN PH",
    industry: "K-Pop Merchandise & Collectibles",
    hq_city: "Bacolod City",
    is_active: true,
    registry_status: "approved",
    registry_note: "Organization code and v1.3 adapter approved; unit cost not tracked (A1).",
  },
  {
    org_key: 3,
    org_code: "ZPU",
    org_name: "ZPU Computers PH",
    industry: "Computer Parts & IT Hardware",
    hq_city: null,
    is_active: true,
    registry_status: "provisional",
    registry_note: "Organization code provisionally approved (migration 33). Demo sales come from lib/olapDemo.js under the same code.",
  },
];

const ORG_KEY_BY_CODE = Object.fromEntries(ORG_META.map((o) => [o.org_code, o.org_key]));

// generateDemoLines returns OLAP-shaped lines (amounts in centavos, `quantity`, `source_order_id`). The roll-ups below
// read `*_c`, `units` and `order_key`, so map each line once; without this every demo amount came out as NaN.
function demoLineShape(l) {
  return {
    ...l,
    order_key: l.order_key ?? l.source_order_id,
    units: l.units ?? Number(l.quantity || 0),
    gross_c: l.gross_c ?? Number(l.gross || 0),
    discount_c: l.discount_c ?? Number(l.discount || 0),
    net_c: l.net_c ?? Number(l.net || 0),
    tax_c: l.tax_c ?? Number(l.tax || 0),
    shipping_c: l.shipping_c ?? Number(l.shipping || 0),
    total_c: l.total_c ?? Number(l.total || 0),
    cogs_c: l.cogs_c !== undefined ? l.cogs_c : l.cogs ?? null,
    gp_c: l.gp_c !== undefined ? l.gp_c : l.gross_profit ?? null,
  };
}

function buildDemoReporting(today) {
  const lines = generateDemoLines({ endDate: today, days: 365 }).map(demoLineShape);
  const dailyMap = new Map();
  const channelMonthMap = new Map();
  const orgMonthTotals = new Map();

  for (const l of lines) {
    const orgCode = l.organization;
    const orgKey = ORG_KEY_BY_CODE[orgCode] || 99;
    const dk = `${l.day}|${orgCode}`;
    let d = dailyMap.get(dk);
    if (!d) {
      d = {
        date_key: Number(l.day.replace(/-/g, "")),
        full_date: l.day,
        org_key: orgKey,
        org_code: orgCode,
        orderIds: new Set(),
        lines: 0,
        units: 0,
        gross_c: 0,
        discount_c: 0,
        net_c: 0,
        tax_c: 0,
        shipping_c: 0,
        total_c: 0,
        costed_lines: 0,
        net_costed_c: 0,
        cogs_c: 0,
        gp_c: 0,
        hasCost: false,
      };
      dailyMap.set(dk, d);
    }
    d.orderIds.add(l.order_key);
    d.lines += 1;
    d.units += l.units;
    d.gross_c += l.gross_c;
    d.discount_c += l.discount_c;
    d.net_c += l.net_c;
    d.tax_c += l.tax_c;
    d.shipping_c += l.shipping_c;
    d.total_c += l.total_c;
    if (l.cogs_c != null) {
      d.hasCost = true;
      d.costed_lines += 1;
      d.net_costed_c += l.net_c;
      d.cogs_c += l.cogs_c;
      d.gp_c += l.gp_c;
    }

    const cmKey = `${orgCode}|${l.month}|${l.channel}`;
    const cm = channelMonthMap.get(cmKey) || {
      org_key: orgKey,
      org_code: orgCode,
      year_month: l.month,
      channel_type: l.channel,
      orderIds: new Set(),
      net_c: 0,
    };
    cm.orderIds.add(l.order_key);
    cm.net_c += l.net_c;
    channelMonthMap.set(cmKey, cm);

    const omKey = `${orgCode}|${l.month}`;
    const om = orgMonthTotals.get(omKey) || {
      org_key: orgKey,
      org_code: orgCode,
      year_month: l.month,
      orderIds: new Set(),
      net_c: 0,
      net_costed_c: 0,
      gp_c: 0,
      hasCost: false,
    };
    om.orderIds.add(l.order_key);
    om.net_c += l.net_c;
    if (l.gp_c != null) {
      om.hasCost = true;
      om.net_costed_c += l.net_c;
      om.gp_c += l.gp_c;
    }
    orgMonthTotals.set(omKey, om);
  }

  const dailyKpis = [...dailyMap.values()]
    .sort((a, b) => a.full_date.localeCompare(b.full_date) || a.org_key - b.org_key)
    .map((d, idx) => {
      const net = d.net_c / 100;
      const netCosted = d.net_costed_c / 100;
      const cogs = d.hasCost ? d.cogs_c / 100 : null;
      const gp = d.hasCost ? d.gp_c / 100 : null;
      const expenses = d.org_code === "PSG" ? 4200 + (idx % 5) * 350 : d.org_code === "KPOP" ? 2600 + (idx % 4) * 200 : 3800;
      const returnedUnits = idx % 7 === 0 ? 1 + (idx % 3) : 0;
      const refund = returnedUnits > 0 ? Math.round(net * 0.028 * 100) / 100 : 0;
      return {
        date_key: d.date_key,
        full_date: d.full_date,
        org_key: d.org_key,
        org_code: d.org_code,
        orders: d.orderIds.size,
        lines: d.lines,
        units: d.units,
        gross_php: d.gross_c / 100,
        discount_php: d.discount_c / 100,
        net_sales_php: net,
        tax_php: d.tax_c / 100,
        shipping_php: d.shipping_c / 100,
        total_php: d.total_c / 100,
        costed_lines: d.costed_lines,
        net_sales_costed_php: netCosted,
        cost_coverage_pct: net > 0 ? Math.round((netCosted * 1000) / net) / 10 : null,
        cogs_php: cogs,
        gross_profit_php: gp,
        gross_margin_pct: d.hasCost && netCosted > 0 ? Math.round((gp * 10000) / netCosted) / 100 : null,
        returned_units: returnedUnits,
        refund_php: refund,
        tax_refunded_php: 0,
        expenses_php: expenses,
        operating_profit_php: gp != null ? Math.round((gp - expenses) * 100) / 100 : null,
        adjustment_entries: 0,
      };
    });

  // Channel shares per org & month (Walk-in, Online, Unmapped)
  const months = [...new Set([...orgMonthTotals.values()].map((m) => `${m.org_code}|${m.year_month}`))];
  const channelMonthly = [];
  for (const key of months) {
    const [orgCode, ym] = key.split("|");
    const orgKey = ORG_KEY_BY_CODE[orgCode] || 99;
    const rows = ["Walk-in", "Online", "Unmapped"].map((ct) => {
      const m = channelMonthMap.get(`${orgCode}|${ym}|${ct}`);
      return {
        org_key: orgKey,
        org_code: orgCode,
        year_month: ym,
        channel_type: ct,
        orders: m ? m.orderIds.size : 0,
        net_sales_php: m ? m.net_c / 100 : 0,
      };
    });
    const totOrders = rows.reduce((s, r) => s + r.orders, 0);
    const totNet = rows.reduce((s, r) => s + r.net_sales_php, 0);
    for (const r of rows) {
      channelMonthly.push({
        ...r,
        orders_share_pct: totOrders > 0 ? Math.round((r.orders * 10000) / totOrders) / 100 : 0,
        net_sales_share_pct: totNet > 0 ? Math.round((r.net_sales_php * 10000) / totNet) / 100 : 0,
      });
    }
  }

  // Company-wide channel share monthly
  const allMonths = [...new Set(channelMonthly.map((r) => r.year_month))].sort();
  const channelCompany = [];
  for (const ym of allMonths) {
    const rows = ["Walk-in", "Online", "Unmapped"].map((ct) => {
      const subset = channelMonthly.filter((r) => r.year_month === ym && r.channel_type === ct);
      return {
        year_month: ym,
        channel_type: ct,
        orders: subset.reduce((s, r) => s + r.orders, 0),
        net_sales_php: Math.round(subset.reduce((s, r) => s + r.net_sales_php, 0) * 100) / 100,
      };
    });
    const totOrders = rows.reduce((s, r) => s + r.orders, 0);
    const totNet = rows.reduce((s, r) => s + r.net_sales_php, 0);
    for (const r of rows) {
      channelCompany.push({
        ...r,
        orders_share_pct: totOrders > 0 ? Math.round((r.orders * 10000) / totOrders) / 100 : 0,
        net_sales_share_pct: totNet > 0 ? Math.round((r.net_sales_php * 10000) / totNet) / 100 : 0,
      });
    }
  }

  // Monthly targets vs actual for the latest 3 months
  const recentMonths = allMonths.slice(-3);
  const targetsVsActual = [];
  for (const om of orgMonthTotals.values()) {
    if (!recentMonths.includes(om.year_month)) continue;
    const netActual = om.net_c / 100;
    const netTarget = Math.round((netActual * (om.org_code === "KPOP" ? 0.94 : 1.05)) / 100) * 100;
    targetsVsActual.push({
      org_key: om.org_key,
      org_code: om.org_code,
      target_month_key: Number(`${om.year_month.replace("-", "")}01`),
      year_month: om.year_month,
      metric: "net_sales",
      target_amount_php: netTarget,
      actual: netActual,
      attainment_pct: netTarget > 0 ? Math.round((netActual * 1000) / netTarget) / 10 : null,
      cost_coverage_pct: null,
    });
    if (om.hasCost) {
      const gpActual = om.gp_c / 100;
      const gpTarget = Math.round((gpActual * 1.04) / 100) * 100;
      targetsVsActual.push({
        org_key: om.org_key,
        org_code: om.org_code,
        target_month_key: Number(`${om.year_month.replace("-", "")}01`),
        year_month: om.year_month,
        metric: "gross_profit",
        target_amount_php: gpTarget,
        actual: gpActual,
        attainment_pct: gpTarget > 0 ? Math.round((gpActual * 1000) / gpTarget) / 10 : null,
        cost_coverage_pct: om.net_c > 0 ? Math.round((om.net_costed_c * 1000) / om.net_c) / 10 : null,
      });
    }
  }

  return { dailyKpis, channelMonthly, channelCompany, targetsVsActual, lines };
}

export function createDemoStore(today = manilaToday()) {
  const { dailyKpis, channelMonthly, channelCompany, targetsVsActual } = buildDemoReporting(today);
  const nowIso = new Date().toISOString();
  const h1 = new Date(Date.now() - 42 * 60 * 1000).toISOString();
  const h2 = new Date(Date.now() - 95 * 60 * 1000).toISOString();

  const connections = [
    {
      org_key: 1,
      org_code: "PSG",
      transport: "data_api",
      schedule_minutes: 60,
      is_enabled: true,
      status: "ok",
      last_success_at: h1,
      last_check_at: h1,
      last_check_result: "ok",
    },
    {
      org_key: 2,
      org_code: "KPOP",
      transport: "data_api",
      schedule_minutes: 60,
      is_enabled: true,
      status: "ok",
      last_success_at: h2,
      last_check_at: h2,
      last_check_result: "ok",
    },
    {
      org_key: 3,
      org_code: "ZPU",
      transport: "data_api",
      schedule_minutes: 120,
      is_enabled: true,
      status: "ok",
      last_success_at: h1,
      last_check_at: h1,
      last_check_result: "ok",
    },
  ];

  const sourceSystems = [
    {
      source_system_key: 1,
      org_key: 1,
      org_code: "PSG",
      system_code: "progear_supabase",
      system_name: "ProSportsGear PH Store DB",
      contract_version: "1.3",
      approval_status: "provisional",
      is_active: true,
    },
    {
      source_system_key: 2,
      org_key: 2,
      org_code: "KPOP",
      system_code: "kpophaven_supabase",
      system_name: "KpopHAVEN PH Store DB",
      contract_version: "1.3",
      approval_status: "approved",
      is_active: true,
    },
  ];

  const checkpoints = [
    { org_key: 1, org_code: "PSG", system_code: "progear_supabase", entity: "order_lines", cursor_updated_at: h1, last_success_at: h1, last_batch_id: 104 },
    { org_key: 1, org_code: "PSG", system_code: "progear_supabase", entity: "products", cursor_updated_at: h1, last_success_at: h1, last_batch_id: 103 },
    { org_key: 1, org_code: "PSG", system_code: "progear_supabase", entity: "control_totals", cursor_updated_at: h1, last_success_at: h1, last_batch_id: 105 },
    { org_key: 2, org_code: "KPOP", system_code: "kpophaven_supabase", entity: "order_lines", cursor_updated_at: h2, last_success_at: h2, last_batch_id: 102 },
    { org_key: 2, org_code: "KPOP", system_code: "kpophaven_supabase", entity: "products", cursor_updated_at: h2, last_success_at: h2, last_batch_id: 101 },
    { org_key: 2, org_code: "KPOP", system_code: "kpophaven_supabase", entity: "control_totals", cursor_updated_at: h2, last_success_at: h2, last_batch_id: 106 },
  ];

  const batches = [
    { batch_id: 106, org_key: 2, org_code: "KPOP", system_code: "kpophaven_supabase", entity: "control_totals", run_type: "incremental", status: "succeeded", retry_of: null, updated_since: addDays(today, -1), updated_until: today, records_received: 14, records_accepted: 14, records_rejected: 0, records_processed: 14, failure_code: null, queued_at: h2, started_at: h2, finished_at: h2 },
    { batch_id: 105, org_key: 1, org_code: "PSG", system_code: "progear_supabase", entity: "control_totals", run_type: "incremental", status: "succeeded", retry_of: null, updated_since: addDays(today, -1), updated_until: today, records_received: 14, records_accepted: 14, records_rejected: 0, records_processed: 14, failure_code: null, queued_at: h1, started_at: h1, finished_at: h1 },
    { batch_id: 104, org_key: 1, org_code: "PSG", system_code: "progear_supabase", entity: "order_lines", run_type: "incremental", status: "partial", retry_of: null, updated_since: addDays(today, -1), updated_until: today, records_received: 182, records_accepted: 180, records_rejected: 2, records_processed: 182, failure_code: null, queued_at: h1, started_at: h1, finished_at: h1 },
    { batch_id: 102, org_key: 2, org_code: "KPOP", system_code: "kpophaven_supabase", entity: "order_lines", run_type: "incremental", status: "succeeded", retry_of: null, updated_since: addDays(today, -1), updated_until: today, records_received: 215, records_accepted: 215, records_rejected: 0, records_processed: 215, failure_code: null, queued_at: h2, started_at: h2, finished_at: h2 },
  ];

  const syncLogs = [
    { log_id: 404, batch_id: 104, org_key: 1, org_code: "PSG", logged_at: h1, level: "warning", event: "record.quarantined", message: "2 order_lines quarantined due to discount exceeding gross total.", details: { rejected: 2 } },
    { log_id: 403, batch_id: 104, org_key: 1, org_code: "PSG", logged_at: h1, level: "info", event: "batch.finished", message: "Loaded 180 of 182 order_lines; checkpoint advanced.", details: { accepted: 180 } },
    { log_id: 402, batch_id: 102, org_key: 2, org_code: "KPOP", logged_at: h2, level: "info", event: "batch.finished", message: "Loaded 215 order_lines with cost_basis = not_tracked (A1).", details: { accepted: 215 } },
  ];

  const connectionChecks = [
    { id: 12, org_key: 1, org_code: "PSG", checked_at: h1, result: "ok", detail: "meta v1.3 verified", latency_ms: 148 },
    { id: 11, org_key: 2, org_code: "KPOP", checked_at: h2, result: "ok", detail: "meta v1.3 verified", latency_ms: 162 },
  ];

  const orgCapabilities = [
    {
      org_key: 1,
      org_code: "PSG",
      captured_at: h1,
      contract_version: "1.3",
      timezone: "Asia/Manila",
      currency_code: "PHP",
      order_time_precision: "datetime",
      tax_basis: "not_tracked",
      supports: { returns: true, expenses: false, targets: false, inventory_history: false, channel: false },
    },
    {
      org_key: 2,
      org_code: "KPOP",
      captured_at: h2,
      contract_version: "1.3",
      timezone: "Asia/Manila",
      currency_code: "PHP",
      order_time_precision: "date",
      tax_basis: "not_tracked",
      supports: { returns: false, expenses: false, targets: false, inventory_history: false, channel: false },
    },
  ];

  const rawRecords = [
    { raw_id: 3005, batch_id: 104, org_key: 1, org_code: "PSG", entity: "order_lines", source_id: "ORD-8821-2", source_updated_at: h1, payload: { source_order_id: "ORD-8821", line_no: 2, unit_price: 1295, discount_amount: 1500 }, status: "rejected", reject_reasons: ["DISCOUNT_EXCEEDS_GROSS"], received_at: h1 },
    { raw_id: 3004, batch_id: 104, org_key: 1, org_code: "PSG", entity: "order_lines", source_id: "ORD-8821-1", source_updated_at: h1, payload: { source_order_id: "ORD-8821", line_no: 1, unit_price: 5995, quantity: 1 }, status: "loaded", reject_reasons: null, received_at: h1 },
    { raw_id: 3003, batch_id: 102, org_key: 2, org_code: "KPOP", entity: "order_lines", source_id: "KP-4410-1", source_updated_at: h2, payload: { source_order_id: "KP-4410", line_no: 1, unit_price: 1150, cost_basis: "not_tracked" }, status: "loaded", reject_reasons: null, received_at: h2 },
  ];

  const fxRates = [
    { rate_date: today, currency_code: "USD", php_per_unit: 58.5, source: "placeholder", updated_at: h1 },
    { rate_date: addDays(today, -1), currency_code: "USD", php_per_unit: 58.35, source: "placeholder", updated_at: h2 },
  ];

  const adjustments = [
    { adjustment_id: 1, org_key: 1, org_code: "PSG", date_key: Number(addDays(today, -1).replace(/-/g, "")), full_date: addDays(today, -1), measure: "expense", amount_php: 450.0, reason: "Courier adjustment verified against invoice", created_by: "00000000-0000-0000-0000-000000000001", created_at: h2 },
  ];

  const reportRuns = [
    { run_id: 702, occurred_at: h1, user_id: "00000000-0000-0000-0000-000000000002", user_name: "Executive Reviewer", role: "executive", report_key: "r1_company_sales", report_title: "Company-Wide Sales by Month", source_mode: "demo", request_payload: { dimensions: ["month", "organization"], measures: ["net_sales", "orders"] }, row_count: 24, duration_ms: 18, status: "success", error_code: null },
    { run_id: 701, occurred_at: h2, user_id: "00000000-0000-0000-0000-000000000001", user_name: "Operations Super Admin", role: "super_admin", report_key: "olap_custom", report_title: "OLAP Custom Query", source_mode: "demo", request_payload: { dimensions: ["category"], measures: ["net_sales", "gross_margin_pct"] }, row_count: 8, duration_ms: 14, status: "success", error_code: null },
  ];

  const quarantine = [
    {
      quarantine_id: 901,
      batch_id: 104,
      org_key: 1,
      org_code: "PSG",
      entity: "order_lines",
      source_record_key: "ORD-8821-2",
      payload: { source_order_id: "ORD-8821", line_no: 2, quantity: 1, unit_price: 1295, discount_amount: 1500, discount_basis: "tracked" },
      reasons: ["DISCOUNT_EXCEEDS_GROSS"],
      status: "open",
      received_at: h1,
      reviewed_by: null,
      reviewed_at: null,
      review_note: null,
      replayed_in_batch: null,
    },
    {
      quarantine_id: 900,
      batch_id: 104,
      org_key: 1,
      org_code: "PSG",
      entity: "order_lines",
      source_record_key: "ORD-8804-1",
      payload: { source_order_id: "ORD-8804", line_no: 1, quantity: 2, unit_price: 895, cost_basis: "tracked", unit_cost: -10 },
      reasons: ["NEGATIVE_UNIT_COST"],
      status: "replay_requested",
      received_at: h2,
      reviewed_by: "demo-admin",
      reviewed_at: h1,
      review_note: "Source organization fixed unit_cost; awaiting next replay.",
      replayed_in_batch: null,
    },
  ];

  const reconciliation = [
    { org_key: 1, org_code: "PSG", control_date: today, control_lines: 22, control_net_sales: 54210.0, loaded_lines: 21, loaded_net_sales: 52915.0, diff_net_sales: -1295.0, tolerance_php: 1.0, status: "mismatch", checked_at: h1 },
    { org_key: 1, org_code: "PSG", control_date: addDays(today, -1), control_lines: 24, control_net_sales: 61400.0, loaded_lines: 24, loaded_net_sales: 61400.0, diff_net_sales: 0.0, tolerance_php: 1.0, status: "matched", checked_at: h1 },
    { org_key: 2, org_code: "KPOP", control_date: today, control_lines: 26, control_net_sales: 43890.0, loaded_lines: 26, loaded_net_sales: 43890.0, diff_net_sales: 0.0, tolerance_php: 1.0, status: "matched", checked_at: h2 },
    { org_key: 2, org_code: "KPOP", control_date: addDays(today, -1), control_lines: 25, control_net_sales: 41250.0, loaded_lines: 25, loaded_net_sales: 41250.0, diff_net_sales: 0.0, tolerance_php: 1.0, status: "matched", checked_at: h2 },
  ];

  // Inventory snapshot preview (demo only; D10 notes live stores do not send inventory snapshots yet)
  const inventory = [
    { org_key: 1, org_code: "PSG", snapshot_date: today, source_product_id: "PSG-101", sku: "NK-PEG-42", product_name: "Pegasus Road Runner", quantity_on_hand: 18, quantity_reserved: 2, reorder_level: 10, stock_status: "In stock", reorder_level_missing: false, units_sold_30d: 34, days_of_inventory: 15.9, suggested_replenishment: 2, cost_basis: "estimated", inventory_value_php: 64800 },
    { org_key: 1, org_code: "PSG", snapshot_date: today, source_product_id: "PSG-106", sku: "ML-BG4500", product_name: "BG4500 Basketball", quantity_on_hand: 4, quantity_reserved: 1, reorder_level: 8, stock_status: "Low stock", reorder_level_missing: false, units_sold_30d: 19, days_of_inventory: 6.3, suggested_replenishment: 12, cost_basis: "estimated", inventory_value_php: 8400 },
    { org_key: 1, org_code: "PSG", snapshot_date: today, source_product_id: "PSG-108", sku: "YN-AST22", product_name: "Astrox 22 Racket", quantity_on_hand: 0, quantity_reserved: 0, reorder_level: 5, stock_status: "Out of stock", reorder_level_missing: false, units_sold_30d: 11, days_of_inventory: 0, suggested_replenishment: 10, cost_basis: "estimated", inventory_value_php: 0 },
  ];

  const users = [
    { id: "00000000-0000-0000-0000-000000000001", email: "admin@omnispace.local", full_name: "Operations Super Admin", role: "super_admin", is_active: true, archived_at: null, created_at: addDays(today, -40), last_sign_in_at: nowIso },
    { id: "00000000-0000-0000-0000-000000000002", email: "exec.owner@omnispace.local", full_name: "Executive Reviewer", role: "executive", is_active: true, archived_at: null, created_at: addDays(today, -35), last_sign_in_at: h2 },
    { id: "00000000-0000-0000-0000-000000000003", email: "new.analyst@omnispace.local", full_name: "Pending Analyst", role: "executive", is_active: false, archived_at: null, created_at: addDays(today, -2), last_sign_in_at: null },
  ];

  const auditLogs = [
    { id: 5003, occurred_at: h1, actor_id: users[0].id, actor_type: "super_admin", org_key: 1, action: "quarantine.request_replay", entity: "integration.quarantine_record", entity_id: "900", result: "success", details: { old: "open", new: "replay_requested" }, request_id: "req-demo-3" },
    { id: 5002, occurred_at: h2, actor_id: users[0].id, actor_type: "super_admin", org_key: null, action: "user.activated", entity: "app.profiles", entity_id: users[1].id, result: "success", details: {}, request_id: "req-demo-2" },
    { id: 5001, occurred_at: addDays(today, -1), actor_id: null, actor_type: "system", org_key: null, action: "migration.reporting", entity: "reporting", entity_id: null, result: "success", details: { milestone: 5 }, request_id: "system" },
  ];

  const settings = {
    workspace_name: "OmniSpace Operations",
    base_currency: "PHP",
    sync_interval_minutes: 60,
    reconciliation_tolerance_php: 1.0,
    export_row_limit: 20000,
    raw_retention_days: 30,
    default_date_range: "last_30_days",
    margin_good_pct: 30,
    margin_watch_pct: 20,
    return_rate_good_pct: 3,
    return_rate_watch_pct: 6,
    require_admin_mfa: true,
  };

  return {
    organizations: ORG_META,
    connections,
    sourceSystems,
    checkpoints,
    batches,
    syncLogs,
    connectionChecks,
    orgCapabilities,
    rawRecords,
    fxRates,
    adjustments,
    reportRuns,
    quarantine,
    reconciliation,
    dailyKpis,
    targetsVsActual,
    channelMonthly,
    channelCompany,
    inventory,
    users,
    auditLogs,
    settings,
    preferences: {
      full_name: "Operations Super Admin",
      display_currency: "PHP",
      theme: "system",
      timezone: "Asia/Manila",
      default_date_range: "last_30_days",
    },
  };
}

let sharedDemoStore = null;

export function getDemoStore(today = manilaToday()) {
  if (!sharedDemoStore) sharedDemoStore = createDemoStore(today);
  return sharedDemoStore;
}

export function updateDemoStore(updater) {
  const cur = getDemoStore();
  sharedDemoStore = typeof updater === "function" ? updater(cur) : updater;
  return sharedDemoStore;
}

export function recordDemoReportRun({ reportKey, reportTitle, requestPayload = {}, rowCount = 0, durationMs = 12, status = "success", errorCode = null }) {
  const cur = getDemoStore();
  const nextId = (cur.reportRuns[0]?.run_id || 700) + 1;
  const entry = {
    run_id: nextId,
    occurred_at: new Date().toISOString(),
    user_id: "demo-session",
    user_name: "Demo Reviewer",
    role: "super_admin",
    report_key: reportKey,
    report_title: reportTitle,
    source_mode: "demo",
    request_payload: requestPayload,
    row_count: rowCount,
    duration_ms: durationMs,
    status,
    error_code: errorCode,
  };
  cur.reportRuns = [entry, ...cur.reportRuns].slice(0, 100);
  return entry;
}

export function recordDemoExport({ screen, format = "csv", rowCount = 0, currency = "PHP", details = {} }) {
  const cur = getDemoStore();
  const nextId = (cur.auditLogs[0]?.id || 5000) + 1;
  const entry = {
    id: nextId,
    occurred_at: new Date().toISOString(),
    actor_id: "demo-session",
    actor_type: "super_admin",
    org_key: null,
    action: `export.${format}`,
    entity: screen,
    entity_id: null,
    result: "success",
    details: { row_count: rowCount, currency, ...details },
    request_id: `demo-exp-${nextId}`,
  };
  cur.auditLogs = [entry, ...cur.auditLogs].slice(0, 200);
  return entry;
}
