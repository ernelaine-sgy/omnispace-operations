// Ready-made reports: the fixed catalog of System Documentation 4.5.1, each mapped to one OLAP operation and run
// through the same api.olap call as the Explorer (FR-29, 23.7). A report is a saved Explorer state; "Open in Explorer"
// loads it there so the user can keep drilling.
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
    name: "Net sales by organization, by month",
    operation: "Roll-up",
    state: { dimensions: ["organization", "month"], measures: ["net_sales"], mode: "rollup" },
  },
  {
    id: "org_category_product",
    name: "Organization to category to product",
    operation: "Drill-down",
    state: { dimensions: ["organization", "category", "product"], measures: ["net_sales", "units"], mode: "rollup" },
  },
  {
    id: "online_only",
    name: "Online only sales",
    operation: "Slice",
    state: { dimensions: ["organization"], measures: ["net_sales", "orders"], mode: "group", filters: { channel: ["Online"] } },
  },
  {
    id: "dice_two_orgs",
    name: "Two organizations, three categories, last quarter",
    operation: "Dice",
    state: { dimensions: ["organization", "category"], measures: ["net_sales", "gross_margin_pct"], mode: "group" },
    lastQuarter: true,
    needs: "Pick two organizations and three categories under Filters, then run.",
  },
  {
    id: "region_channel_quarter",
    name: "Region by channel by quarter",
    operation: "Pivot",
    state: { dimensions: ["region", "quarter", "channel"], measures: ["net_sales"], mode: "group" },
    pivot: { colDim: "channel", measure: "net_sales" },
  },
  {
    id: "cube_org_channel",
    name: "All subtotal combinations of organization and channel",
    operation: "Cube",
    state: { dimensions: ["organization", "channel"], measures: ["orders", "net_sales"], mode: "cube" },
  },
  {
    id: "walkin_online_share",
    name: "Walk-in versus online percentage",
    operation: "Roll-up with ratio",
    state: { dimensions: ["organization", "month", "channel"], measures: ["orders", "net_sales"], mode: "rollup" },
    share: true,
  },
  {
    id: "discount_tax",
    name: "Discount and tax summary",
    operation: "Roll-up",
    state: { dimensions: ["organization", "month"], measures: ["discounts", "taxes"], mode: "rollup" },
  },
  {
    id: "stock_coverage",
    name: "Stock coverage by product",
    operation: "Slice and drill-down",
    unavailable:
      "Needs inventory snapshots, which no organization sends yet, and a days-of-inventory measure, which the warehouse does not have yet.",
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
