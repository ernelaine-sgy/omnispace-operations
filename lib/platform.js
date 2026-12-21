// Shared Supabase `api` schema client helpers, error mapping, KPI aggregation, and CSV downloads.
// All database reads go through the `api` schema (views/RPCs); all writes go through audited RPCs.

import { addDays, manilaToday, toCsv } from "./olap";
import { getSupabase } from "./supabase";
import { PERIOD_OPTIONS, periodBounds } from "./periods.js";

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
  MFA_REQUIRED: "Two-step verification is required for Super Admin changes. Enter the code from your authenticator app (Settings → Two-step verification), then try again.",
  MFA_ENROL_FIRST: "Verify this session with your authenticator app before you require two-step verification, so you cannot lock yourself out.",
  CANNOT_MODIFY_SELF: "You cannot change your own role or activation state.",
  USER_NOT_FOUND: "That user account was not found.",
  INVALID_ROLE: "Role must be Executive or Super Admin.",
  INVALID_SETTING: "That setting value is outside the allowed range.",
  NOTE_REQUIRED: "Please enter a review note of at least 3 characters.",
  INVALID_ACTION: "Unknown quarantine review action.",
  INVALID_TRANSITION: "That change is not allowed from the item's current status. Refresh to see its latest state.",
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
  NOT_ACTIVE: "Your account is not active yet. A Super Admin has to approve it.",
  INSIGHT_NOT_FOUND: "That insight was not found, or you cannot see its organization.",
  ACTION_NOT_FOUND: "That action was not found, or you cannot see its organization.",
  ACTION_CLOSED: "That action is already closed.",
  BAD_TITLE: "Give the action a title of 3 to 200 characters.",
  BAD_DUE_DATE: "Pick a due date from today on.",
  BAD_OWNER: "Pick an active person as the owner.",
  BAD_PRIORITY: "Priority must be high, medium or low.",
  UNKNOWN_METRIC: "That measure is not available.",
  UNKNOWN_ORGANIZATION: "That organization was not found.",
  BAD_DATE_RANGE: "Pick a date range of up to five years, with the start before the end.",
  BAD_GROUP: "That breakdown is not available for the profit bridge.",
  UNKNOWN_FILTER_DIMENSION: "One of the filters is not available here.",
  BAD_PAGE: "That page is outside the results.",
  UNKNOWN_RULE: "That rule was not found.",
  UNKNOWN_PARAM: "That rule setting does not exist.",
  BAD_PARAM_VALUE: "Rule settings must be numbers between 0 and 100,000.",
  BAD_CATEGORY: "Category names must be 1 to 120 characters.",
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
      text: "This data is not available right now. Please try again later.",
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
      text: `${featureLabel} is not available right now. Please try again later.`,
    };
  }
  const matched = Object.keys(API_ERROR_MAP).find((k) => msg.includes(k));
  return {
    kind: "error",
    text: matched ? API_ERROR_MAP[matched] : msg,
  };
}

// Reporting periods live in lib/periods.js, the same list on every screen (user request, 21 Dec 2026). These names
// stay for older callers: dateBounds(key, today, from, to) is periodBounds with custom dates.
export const DATE_RANGES = PERIOD_OPTIONS;

export function dateBounds(rangeKey, today = manilaToday(), customFrom = "", customTo = "") {
  return periodBounds(rangeKey, today, { from: customFrom, to: customTo });
}

// The server returns at most 1,000 rows per request (Supabase max_rows), whatever limit is asked for, so a larger
// read is fetched in pages; otherwise a long list (for example 605 inventory rows) would be cut off silently.
export const PAGE_ROWS = 1000;

function applyFilters(q, filters) {
  for (const f of filters) {
    if (f.op === "eq") q = q.eq(f.col, f.val);
    else if (f.op === "neq") q = q.neq(f.col, f.val);
    else if (f.op === "gt") q = q.gt(f.col, f.val);
    else if (f.op === "gte") q = q.gte(f.col, f.val);
    else if (f.op === "lte") q = q.lte(f.col, f.val);
  }
  return q;
}

export async function apiSelect(view, { order, ascending = false, limit = PAGE_ROWS, filters = [] } = {}) {
  const want = limit || Infinity;
  const out = [];
  for (let offset = 0; out.length < want; offset += PAGE_ROWS) {
    let q = applyFilters(getSupabase().schema("api").from(view).select("*"), filters);
    if (order) q = q.order(order, { ascending });
    const size = Math.min(PAGE_ROWS, want - out.length);
    const { data, error } = await q.range(offset, offset + size - 1);
    if (error) throw error;
    out.push(...(data || []));
    if (!data || data.length < size) break;
  }
  return out;
}

// Every row of a view that matches the filters, page by page.
export const apiSelectAll = (view, opts = {}) => apiSelect(view, { ...opts, limit: 0 });

// Row count only (no rows downloaded), e.g. open held records for one store.
export async function apiCount(view, filters = []) {
  const q = applyFilters(getSupabase().schema("api").from(view).select("*", { count: "exact", head: true }), filters);
  const { count, error } = await q;
  if (error) throw error;
  return count ?? 0;
}

export async function apiRpc(fn, args = {}) {
  const { data, error } = await getSupabase().schema("api").rpc(fn, args);
  if (error) throw error;
  return data;
}

// Outbound audit helpers (FR-28, FR-29; database update 58). They never block the download or the report, but they
// return whether the event was recorded, so a screen can say so when it was not (system review G-02): an export
// that leaves no trace must not pass silently.
export const EXPORT_NOT_AUDITED =
  "The file was downloaded, but the export could not be recorded in Activity Logs. Ask a Super Admin to check that database update 58 is applied.";

export async function logExportEvent({ screen, format = "csv", rowCount = 0, currency = "PHP", details = {} }) {
  try {
    const res = await apiRpc("log_export", {
      p_screen: screen,
      p_format: format,
      p_row_count: rowCount,
      p_currency: currency,
      p_details: details,
    });
    return Boolean(res?.logged);
  } catch {
    return false;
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
    await apiRpc("log_report_run", {
      p_report_key: reportKey,
      p_report_title: reportTitle,
      p_request_payload: requestPayload,
      p_row_count: rowCount,
      p_duration_ms: durationMs,
      p_status: status,
      p_error_code: errorCode,
    });
    return true;
  } catch {
    return false;
  }
}

// KPI roll-ups live in lib/kpiMath.js (plain functions, no Supabase import) so node tests can load them.
export { summarizeDailyKpis, groupDailyTrend } from "./kpiMath.js";

export const SYSTEM_SETTING_SPECS = [
  {
    key: "require_admin_mfa",
    label: "Require two-step verification for Super Admin changes",
    type: "boolean",
    defaultValue: false,
    help:
      "When on, every Super Admin change (users, connections, settings, targets) needs a session verified with an authenticator app. Enrol your app under Two-step verification first; it can only be switched on from a verified session.",
  },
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
];
