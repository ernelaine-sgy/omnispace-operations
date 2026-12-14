// Ready-made reports: the fixed catalog of System Documentation 4.5.1, each mapped to one OLAP operation and run
// through the same api.olap call as the Explorer (FR-29, 23.7). A report is a saved Explorer state; "Open in Explorer"
// loads it there so the user can keep drilling. `code` is the report's key in app.report_catalog (migration 34), which
// the run history and the export log use.
import { addDays } from "./olap.js";

// The last full calendar quarter before `today` (ISO dates).
export function lastFullQuarter(today) {
  const [y, m] = today.split("-").map(Number);
  const q = Math.floor((m - 1) / 3); // 0..3, current quarter
  const startMonth = q === 0 ? 10 : (q - 1) * 3 + 1;
  const year = q === 0 ? y - 1 : y;
  const from = `${year}-${String(startMonth).padStart(2, "0")}-01`;
  const nextStart = startMonth === 10 ? `${year + 1}-01-01` : `${year}-${String(startMonth + 3).padStart(2, "0")}-01`;
  return { from, to: addDays(nextStart, -1) };
}

export const REPORTS = [
  {
    id: "net_sales_org_month",
    code: "RPT-001",
    name: "Net sales by organization, by month",
    operation: "Roll-up",
    state: { dimensions: ["organization", "month"], measures: ["net_sales"], mode: "rollup" },
  },
  {
    id: "org_category_product",
    code: "RPT-002",
    name: "Organization to category to product",
    operation: "Drill-down",
    state: { dimensions: ["organization", "category", "product"], measures: ["net_sales", "units"], mode: "rollup" },
  },
  {
    id: "online_only",
    code: "RPT-003",
    name: "Online only sales",
    operation: "Slice",
    state: { dimensions: ["organization"], measures: ["net_sales", "orders"], mode: "group", filters: { channel: ["Online"] } },
  },
  {
    id: "dice_two_orgs",
    code: "RPT-004",
    name: "Two organizations, three categories, last quarter",
    operation: "Dice",
    state: { dimensions: ["organization", "category"], measures: ["net_sales", "gross_margin_pct"], mode: "group" },
    lastQuarter: true,
    needs: "Pick two organizations and three categories under Filters, then run.",
  },
  {
    id: "region_channel_quarter",
    code: "RPT-005",
    name: "Region by channel by quarter",
    operation: "Pivot",
    state: { dimensions: ["region", "quarter", "channel"], measures: ["net_sales"], mode: "group" },
    pivot: { colDim: "channel", measure: "net_sales" },
  },
  {
    id: "cube_org_channel",
    code: "RPT-006",
    name: "All subtotal combinations of organization and channel",
    operation: "Cube",
    state: { dimensions: ["organization", "channel"], measures: ["orders", "net_sales"], mode: "cube" },
  },
  {
    id: "walkin_online_share",
    code: "RPT-007",
    name: "Walk-in versus online percentage",
    operation: "Roll-up with ratio",
    state: { dimensions: ["organization", "month", "channel"], measures: ["orders", "net_sales"], mode: "rollup" },
    share: true,
  },
  {
    id: "discount_tax",
    code: "RPT-008",
    name: "Discount and tax summary",
    operation: "Roll-up",
    state: { dimensions: ["organization", "month"], measures: ["discounts", "taxes"], mode: "rollup" },
  },
  {
    id: "stock_coverage",
    code: "RPT-009",
    name: "Stock coverage by product",
    operation: "Slice and drill-down",
    stock: true, // runs api.stock_coverage (migration 34), not api.olap: inventory is a snapshot, not a sum of sales
  },
];

// Walk-in versus online share (FR-7): each channel row divided by its organization-and-month subtotal row. Both
// numbers are sums returned by the database, so the ratio is sum over sum at the level shown (21.6). Subtotal rows
// get no share. Returns rows with share_orders and share_net_sales added (percent, 1 decimal) or null.
export function addChannelShare(result) {
  const rows = result?.rows || [];
  const key = (r) => JSON.stringify([r.organization, r.organization_is_total, r.month, r.month_is_total]);
  const parents = new Map();
  for (const r of rows) if (r.channel_is_total && !r.month_is_total) parents.set(key(r), r);
  const pct = (a, b) => (a == null || b == null || Number(b) === 0 ? null : Math.round((1000 * Number(a)) / Number(b)) / 10);
  return {
    ...result,
    rows: rows.map((r) => {
      if (r.channel_is_total || r.month_is_total) return { ...r, share_orders: null, share_net_sales: null };
      const p = parents.get(key(r));
      return { ...r, share_orders: p ? pct(r.orders, p.orders) : null, share_net_sales: p ? pct(r.net_sales, p.net_sales) : null };
    }),
  };
}

// Stock coverage (4.5.1): Organization -> Category -> Product. The slice is the organization (and category) filter.
export const STOCK_LEVELS = ["organization", "category", "product"];

export function stockDrill(state, row) {
  const i = STOCK_LEVELS.indexOf(state.level);
  if (i < 0 || i === STOCK_LEVELS.length - 1) return null;
  const filters = { ...state.filters, organization: [row.organization] };
  if (state.level === "category") filters.category = [row.category];
  return { level: STOCK_LEVELS[i + 1], filters };
}

// The request for api.stock_coverage. `org` is the scope chosen on the tab (null = all organizations); a drill keeps
// the organization it went into.
export function stockRequest(state, org) {
  const filters = { ...state.filters };
  if (org && !filters.organization) filters.organization = [org];
  return { p_level: state.level, p_filters: filters, p_limit: 1000 };
}

export function stockCsvRows(result) {
  const level = result?.level || "organization";
  const header = ["Organization", ...(level !== "organization" ? ["Category"] : []), ...(level === "product" ? ["Product", "SKU"] : []),
    "Products", "On hand", "Units sold in 30 days", "Days of inventory", "Out of stock", "Low stock", "Snapshot date"];
  const rows = (result?.rows || []).map((r) => [
    r.organization,
    ...(level !== "organization" ? [r.category ?? "(blank)"] : []),
    ...(level === "product" ? [r.product, r.sku] : []),
    r.products, r.on_hand, r.units_sold_30d, r.days_of_inventory, r.out_of_stock, r.low_stock, r.snapshot_date,
  ]);
  const t = result?.total;
  if (t && t.products > 0) {
    rows.push(["Total", ...(level !== "organization" ? [""] : []), ...(level === "product" ? ["", ""] : []),
      t.products, t.on_hand, t.units_sold_30d, t.days_of_inventory, t.out_of_stock, t.low_stock,
      t.first_snapshot_date === t.last_snapshot_date ? t.last_snapshot_date : `${t.first_snapshot_date} to ${t.last_snapshot_date}`]);
  }
  return { header, rows };
}
