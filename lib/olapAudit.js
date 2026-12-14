// The OLAP Explorer's paper trail: the audit entry written before every CSV download (FR-28, flow 23.12) and the
// run history of ready-made reports (FR-29, flow 23.7). Pure functions that build the arguments of api.log_export,
// api.report_run_start and api.report_run_finish (migration 30) and explain their errors; the screen calls them.
import { LIMITS } from "./olap.js";

// Must match c_keys in api.log_export (migration 30). The log describes the query, never the exported rows.
export const EXPORT_DETAIL_KEYS = ["source", "file_name", "view", "mode", "dimensions", "measures", "date_from", "date_to",
  "filters", "pivot_columns", "level", "currency"];
export const EXPORT_DETAILS_MAX_CHARS = 8000;

// A file larger than the cap is refused, not cut (23.12: "ask the user to narrow"). Returns null when it may go.
export function exportTooLarge(rowCount) {
  if (rowCount <= LIMITS.csvRows) return null;
  return `This export has ${rowCount.toLocaleString("en-US")} rows, more than the ${LIMITS.csvRows.toLocaleString("en-US")} a CSV may hold. Narrow the dates, add a filter or remove a dimension, then export again.`;
}

// The CSV's data rows (the header line is not counted).
export function csvDataRows(text) {
  const lines = String(text || "").split("\r\n").filter((l) => l !== "");
  return Math.max(0, lines.length - 1);
}

// Arguments for api.log_export. `request` is the api.olap request the data on screen answers (or null for stock
// coverage, which passes `level` and `filters` itself).
export function exportArgs({ screen, reportCode = null, rowCount, source, fileName, view, request = null, level, filters, pivotColumns }) {
  const d = {
    source,
    file_name: fileName,
    view,
    mode: request?.p_mode,
    dimensions: request?.p_dimensions,
    measures: request?.p_measures,
    date_from: request?.p_date_from,
    date_to: request?.p_date_to,
    filters: filters ?? request?.p_filters,
    pivot_columns: pivotColumns,
    level,
    currency: "PHP", // every amount on these screens is in PHP; the USD toggle is not built
  };
  const details = Object.fromEntries(Object.entries(d).filter(([, v]) => v !== undefined && v !== null));
  // a very long filter list is recorded as counts so the entry stays within the 8,000 characters the log accepts
  if (JSON.stringify(details).length > EXPORT_DETAILS_MAX_CHARS - 500 && details.filters) {
    details.filters = Object.fromEntries(Object.entries(details.filters).map(([k, v]) => [k, `${Array.isArray(v) ? v.length : 0} values`]));
  }
  return { p_screen: screen, p_row_count: rowCount, p_details: details, p_report_code: reportCode };
}

const EXPORT_ERRORS = {
  TOO_MANY_ROWS: "This export has more rows than the export limit set in System settings. Narrow the view, then export again.",
  NOT_ACTIVE: "Your account is not active, so the export could not be recorded.",
  UNAUTHENTICATED: "You are signed out, so the export could not be recorded. Sign in again.",
};

// Why the audit entry could not be written. The download does not go ahead for warehouse data (FR-28: every export
// is logged); for demo data it does, since those rows are made up.
export function explainExportError(error) {
  const msg = String(error?.message || error || "");
  if (error?.code === "PGRST202" || /could not find the function/i.test(msg)) {
    return "The export log is not installed in the warehouse yet (migration 30), so warehouse data cannot be exported. Every export has to be recorded first.";
  }
  if (error?.code === "PGRST106") return "The api schema is not exposed in Supabase yet (decision D18).";
  const code = Object.keys(EXPORT_ERRORS).find((k) => msg.includes(k));
  return code ? EXPORT_ERRORS[code] : `The export could not be recorded (${msg || "unknown error"}), so the file was not downloaded.`;
}

// Writes the audit entry, then says whether the download may go ahead.
// rpc(name, args) -> Promise<{ data, error }> (a Supabase client's .schema("api").rpc, or a stub in tests).
export async function recordExport(rpc, args) {
  const tooBig = exportTooLarge(args.p_row_count);
  if (tooBig) return { ok: false, message: tooBig };
  const demo = args.p_details.source === "demo";
  let res;
  try {
    res = await rpc("log_export", args);
  } catch (e) {
    res = { error: e };
  }
  if (!res?.error) return { ok: true, auditId: res?.data ?? null };
  const message = explainExportError(res.error);
  if (demo) return { ok: true, auditId: null, note: "Demo file downloaded. It could not be recorded in the audit log." };
  return { ok: false, message };
}

// ---------------------------------------------------------------- run history (23.7)
export function runStartArgs({ reportCode, orgCode = null, dateFrom = null, dateTo = null }) {
  return { p_report_code: reportCode, p_org_code: orgCode || null, p_date_from: dateFrom, p_date_to: dateTo, p_currency: "PHP" };
}
export function runFinishArgs(runId, { ok, rowCount = null, reason = null }) {
  return ok
    ? { p_run_id: runId, p_status: "ready", p_row_count: rowCount, p_reason: null }
    : { p_run_id: runId, p_status: "failed", p_row_count: null, p_reason: String(reason || "not given").slice(0, 300) };
}

export function explainHistoryError(error, action = "save") {
  const msg = String(error?.message || error || "");
  const tail = action === "load" ? "so the history cannot be shown" : "so this run was not saved";
  if (error?.code === "PGRST202" || error?.code === "PGRST205" || /could not find/i.test(msg)) {
    return `Run history is not installed in the warehouse yet (migration 30), ${tail}.`;
  }
  if (error?.code === "PGRST106") return `The api schema is not exposed in Supabase yet (decision D18), ${tail}.`;
  if (msg.includes("NOT_ACTIVE")) return `Your account is not active, ${tail}.`;
  return `Run history could not be reached (${msg || "unknown error"}), ${tail}.`;
}

// One line of the history list, in Manila time (dates and times on this screen are Asia/Manila).
export function historyTime(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return String(iso);
  return new Intl.DateTimeFormat("en-PH", {
    timeZone: "Asia/Manila", year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit",
  }).format(d);
}

export const STATUS_LABEL = { running: "Running", ready: "Ready", failed: "Failed" };
