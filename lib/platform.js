// Shared Supabase `api` schema client helpers, error mapping, KPI aggregation, and CSV downloads.
// All database reads go through the `api` schema (views/RPCs); all writes go through audited RPCs.

import { addDays, manilaToday, toCsv } from "./olap";
import { getSupabase } from "./supabase";

export { addDays, manilaToday, toCsv };

export function downloadCsv(name, text) {
  const blob = new Blob([text], { type: "text/csv;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

const API_ERROR_MAP = {
  MFA_REQUIRED: "This action requires a verified MFA (aal2) session.",
  CANNOT_MODIFY_SELF: "You cannot change your own role or activation state.",
  USER_NOT_FOUND: "That user account was not found.",
  INVALID_ROLE: "Role must be Executive or Super Admin.",
  INVALID_SETTING: "That setting value is outside the allowed range.",
  NOTE_REQUIRED: "Please enter a review note of at least 3 characters.",
  INVALID_ACTION: "Unknown quarantine review action.",
  INVALID_TRANSITION: "That quarantine record cannot transition to the requested status.",
  QUARANTINE_NOT_FOUND: "Quarantine record was not found.",
  ORG_NOT_FOUND: "Organization code was not found.",
  ORG_PENDING: "This organization is pending approval and cannot be synced.",
  INVALID_ENTITY: "Unknown contract entity.",
  SOURCE_SYSTEM_NOT_ACTIVE: "No active source system is registered for that organization.",
  BATCH_NOT_FOUND: "Sync batch was not found.",
  CONNECTION_NOT_ENABLED: "Enable the organization connection before requesting a sync.",
  BAD_ENDPOINT: "Endpoint must be https://<project ref>.supabase.co.",
  SECRET_KEY_REFUSED: "Secret or service_role keys are refused. Use the publishable (anon) key only.",
  BAD_PUBLISHABLE_KEY: "Publishable key format is invalid.",
  BAD_SYNC_EMAIL: "Sync email format is invalid.",
  WEAK_SYNC_PASSWORD: "Sync password must be at least 16 characters.",
  INVALID_CURRENCY: "Currency must be a 3-letter ISO code other than PHP.",
  INVALID_FX_RATE: "FX rate must be greater than zero.",
  INVALID_MEASURE: "Unsupported adjustment measure.",
  INVALID_AMOUNT: "Adjustment amount cannot be zero.",
  REASON_REQUIRED: "Reason must be at least 5 characters.",
  FORBIDDEN: "You do not have permission for this action.",
};

export const CONTRACT_ENTITIES = [
  "order_lines",
  "returns",
  "products",
  "inventory_snapshots",
  "expenses",
  "targets",
  "control_totals",
];

export const ADJUSTMENT_MEASURES = [
  "net_sales",
  "discount",
  "tax",
  "shipping",
  "cogs",
  "expense",
  "refund",
];

export function explainApiError(error, featureLabel = "this feature") {
  if (!error) return null;
  const msg = String(error.message || error);
  if (error.code === "PGRST106") {
    return {
      kind: "missing",
      text: "The api schema is not exposed in Supabase Data API yet (decision D18).",
    };
  }
  if (
    error.code === "PGRST202" ||
    error.code === "PGRST205" ||
    error.code === "42P01" ||
    /could not find the (function|table)/i.test(msg)
  ) {
    return {
      kind: "missing",
      text: `${featureLabel} is not installed in the live database yet (migrations M4–M6, decisions D23–D25).`,
    };
  }
  const matched = Object.keys(API_ERROR_MAP).find((k) => msg.includes(k));
  return {
    kind: "error",
    text: matched ? API_ERROR_MAP[matched] : msg,
  };
}

export const DATE_RANGES = [
  { key: "7d", label: "Last 7 days", days: 7 },
  { key: "30d", label: "Last 30 days", days: 30 },
  { key: "90d", label: "Last 90 days", days: 90 },
  { key: "365d", label: "Last 12 months", days: 365 },
];

export function dateBounds(rangeKey, today = manilaToday()) {
  const entry = DATE_RANGES.find((r) => r.key === rangeKey) || DATE_RANGES[1];
  return { from: addDays(today, -(entry.days - 1)), to: today, days: entry.days };
}

export async function apiSelect(view, { order, ascending = false, limit = 1000, filters = [] } = {}) {
  let q = getSupabase().schema("api").from(view).select("*");
  for (const f of filters) {
    if (f.op === "eq") q = q.eq(f.col, f.val);
    else if (f.op === "gte") q = q.gte(f.col, f.val);
    else if (f.op === "lte") q = q.lte(f.col, f.val);
  }
  if (order) q = q.order(order, { ascending });
  if (limit) q = q.limit(limit);
  const { data, error } = await q;
  if (error) throw error;
  return data || [];
}

export async function apiRpc(fn, args = {}) {
  const { data, error } = await getSupabase().schema("api").rpc(fn, args);
  if (error) throw error;
  return data;
}

// Non-blocking outbound audit helpers (FR-28, FR-29). Fail silently if migration 30 is not applied yet.
export async function logExportEvent({ screen, format = "csv", rowCount = 0, currency = "PHP", details = {} }) {
  try {
    return await apiRpc("log_export", {
      p_screen: screen,
      p_format: format,
      p_row_count: rowCount,
      p_currency: currency,
      p_details: details,
    });
  } catch {
    return null;
  }
}

export async function logReportRun({
  reportKey,
  reportTitle,
  requestPayload = {},
  rowCount = 0,
  durationMs = null,
  status = "success",
  errorCode = null,
}) {
  try {
    return await apiRpc("log_report_run", {
      p_report_key: reportKey,
      p_report_title: reportTitle,
      p_request_payload: requestPayload,
      p_row_count: rowCount,
      p_duration_ms: durationMs,
      p_status: status,
      p_error_code: errorCode,
    });
  } catch {
    return null;
  }
}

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

export const SYSTEM_SETTING_SPECS = [
  {
    key: "workspace_name",
    label: "Workspace name",
    type: "text",
    minLen: 1,
    maxLen: 120,
    defaultValue: "OmniSpace Operations",
    help: "Display name for this central analytics workspace (1–120 characters).",
  },
  {
    key: "base_currency",
    label: "Base currency",
    type: "readonly",
    defaultValue: "PHP",
    help: "Locked to PHP in the central warehouse.",
  },
  {
    key: "sync_interval_minutes",
    label: "Default sync interval (minutes)",
    type: "int",
    min: 5,
    max: 1440,
    defaultValue: 60,
    help: "Allowed range: 5 to 1,440 minutes.",
  },
  {
    key: "reconciliation_tolerance_php",
    label: "Reconciliation tolerance (PHP)",
    type: "number",
    min: 0,
    max: 1000000000,
    step: "0.01",
    defaultValue: 1.0,
    help: "Maximum allowed daily net-sales difference before flagging a mismatch (D12 default: PHP 1.00).",
  },
  {
    key: "export_row_limit",
    label: "CSV export row limit",
    type: "int",
    min: 1,
    max: 10000000,
    defaultValue: 20000,
    help: "Maximum rows per CSV download (1 to 10,000,000).",
  },
  {
    key: "raw_retention_days",
    label: "Raw payload retention (days)",
    type: "int",
    min: 1,
    max: 3650,
    defaultValue: 30,
    help: "Days to keep raw payloads before cleanup (System Doc 22.13 default: 30 days).",
  },
  {
    key: "default_date_range",
    label: "Default date range",
    type: "select",
    options: [
      { value: "last_7_days", label: "Last 7 days" },
      { value: "last_30_days", label: "Last 30 days" },
      { value: "last_90_days", label: "Last 90 days" },
      { value: "last_365_days", label: "Last 12 months" },
    ],
    defaultValue: "last_30_days",
    help: "Initial window used by reporting screens.",
  },
  {
    key: "margin_good_pct",
    label: "Gross margin healthy threshold (%)",
    type: "number",
    min: 0,
    max: 100,
    step: "0.1",
    defaultValue: 30,
    help: "0 to 100%.",
  },
  {
    key: "margin_watch_pct",
    label: "Gross margin watch threshold (%)",
    type: "number",
    min: 0,
    max: 100,
    step: "0.1",
    defaultValue: 20,
    help: "0 to 100%.",
  },
  {
    key: "return_rate_good_pct",
    label: "Return rate healthy threshold (%)",
    type: "number",
    min: 0,
    max: 100,
    step: "0.1",
    defaultValue: 3,
    help: "0 to 100%.",
  },
  {
    key: "return_rate_watch_pct",
    label: "Return rate watch threshold (%)",
    type: "number",
    min: 0,
    max: 100,
    step: "0.1",
    defaultValue: 6,
    help: "0 to 100%.",
  },
  {
    key: "require_admin_mfa",
    label: "Require MFA (aal2) for Super Admin actions",
    type: "boolean",
    defaultValue: true,
    help: "Recommended ON. Changing this setting itself requires an aal2 session.",
  },
];
