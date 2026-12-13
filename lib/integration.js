// Data Integration: reads and actions for the Super Admin screen. Everything goes through the api schema:
//   api.admin_connection_overview()   connection status, last / next sync, last error (migration 30, Super Admin)
//   api.v_sync_batches, api.v_sync_log, api.v_quarantine   history, errors, rejected rows (RLS: log + quarantine Super Admin)
//   api.admin_request_sync / admin_set_connection_enabled / admin_configure_connection   (migration 29, MFA required)
// The browser never sees a password after it is typed: it goes straight to the RPC, which stores it in Vault.
import { fetchAll } from "./reporting.js";

// A backfill walks the history in 45-day windows, so most batches are empty windows. The screen lists the batches
// that carried rows or did not succeed, and counts the empty ones it hides (all of them stay in v_sync_batches).
const BATCH_SCAN = 300, BATCH_SHOW = 25;
export function meaningfulBatches(rows, show = BATCH_SHOW) {
  const keep = rows.filter((b) => Number(b.records_received) > 0 || b.status !== "succeeded");
  return { shown: keep.slice(0, show), hiddenEmpty: rows.length - keep.length, scanned: rows.length };
}

export async function loadIntegration(supabase, { orgKey = null, limit = 50 } = {}) {
  const api = supabase.schema("api");
  const ov = await api.rpc("admin_connection_overview");
  if (ov.error) throw ov.error;
  const batchesQ = () => {
    let q = api.from("v_sync_batches").select("*");
    if (orgKey) q = q.eq("org_key", orgKey);
    return q.order("queued_at", { ascending: false }).order("batch_id", { ascending: false }).limit(BATCH_SCAN);
  };
  const logQ = () => {
    let q = api.from("v_sync_log").select("log_id,batch_id,org_key,org_code,logged_at,level,event,message,details")
      .in("event", ["sync.run_finished", "sync.run_failed", "sync.batch_failed"]);
    if (orgKey) q = q.eq("org_key", orgKey);
    return q.order("logged_at", { ascending: false }).limit(limit);
  };
  const quarQ = () => {
    let q = api.from("v_quarantine").select("quarantine_id,org_key,org_code,entity,source_record_key,reasons,status,received_at")
      .in("status", ["open", "replay_requested"]);
    if (orgKey) q = q.eq("org_key", orgKey);
    return q.order("received_at", { ascending: false }).limit(200);
  };
  const [b, l, q] = await Promise.all([batchesQ(), logQ(), quarQ()]);
  for (const r of [b, l, q]) if (r.error) throw r.error;
  return { connections: ov.data || [], batches: b.data || [], runs: l.data || [], quarantine: q.data || [] };
}

/** Reasons in the open quarantine, most frequent first. */
export function quarantineReasons(rows) {
  const m = new Map();
  for (const r of rows) for (const reason of r.reasons || []) {
    const key = `${r.org_code}|${r.entity}|${reason}`;
    m.set(key, (m.get(key) || 0) + 1);
  }
  return [...m.entries()].map(([k, count]) => { const [org_code, entity, reason] = k.split("|"); return { org_code, entity, reason, count }; })
    .sort((a, b) => b.count - a.count);
}

// What each runner failure code means and what to do (codes from supabase/functions/sync-runner).
export const ERROR_HELP = {
  AUTH_FAILED: "The sync account could not sign in to the store's project. Check the sync e-mail and password (Configure), or ask the store's developer whether the account still exists.",
  GATEWAY_DENIED: "The store's gateway refused the sync account. The account was probably removed from omnispace_sync.allowed_user; ask the store's developer to add it back.",
  GATEWAY_MISSING: "The omnispace_sync schema is not installed or not exposed in the store's Data API settings.",
  SOURCE_UNREACHABLE: "The store's project did not answer (after retries). It may be paused (Free plan) or the URL may be wrong.",
  SOURCE_ERROR: "The store's project answered with a server error. Retry later; if it persists, contact the store's developer.",
  SOURCE_REJECTED_REQUEST: "The store's adapter rejected the request. This points to an adapter or contract problem; check the sync log details.",
  BAD_RESPONSE: "The store answered with something that is not a contract v1.3 page. The adapter may have changed.",
  ORG_CODE_MISMATCH: "The connection points at a different store (its adapter reports another organization code). Check the project URL.",
  CONTRACT_VERSION_UNSUPPORTED: "The store's adapter reports a contract version OmniSpace does not support.",
  CURSOR_KEY_MISMATCH: "The adapter's paging cursor did not match its records; the batch was stopped so no rows are skipped. Report to the developer.",
  LOAD_ERROR: "A page could not be loaded into the warehouse. See the sync log.",
  CONFIG_ERROR: "The connection is configured incorrectly (for example a secret key or a wrong URL). Use Configure.",
  CONNECTION_NOT_ENABLED: "The connection is disabled.",
  SECRET_MISSING: "No sync password is stored. Use Configure.",
  RUNNER_ERROR: "Unexpected runner failure. See the Edge Function logs.",
};

/** Client-side checks that mirror the database's (the database still decides). */
export function validateConnectionForm({ endpoint, publishableKey, syncEmail, password }) {
  const errors = {};
  if (!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(endpoint || "")) errors.endpoint = "Use the store's project URL: https://<20-character ref>.supabase.co";
  if ((publishableKey || "").startsWith("sb_secret_")) errors.publishableKey = "That is a secret key. Never use or share it: use the publishable key.";
  else if (!/^(sb_publishable_[A-Za-z0-9_-]{10,200}|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)$/.test(publishableKey || "")) errors.publishableKey = "Paste the store's publishable key (sb_publishable_…).";
  if (!/^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}$/.test(syncEmail || "")) errors.syncEmail = "Enter the sync account's e-mail.";
  if (!password || password.length < 16) errors.password = "At least 16 characters (the store's developer sets it).";
  return errors;
}

/** Turn an RPC error into a message. MFA_REQUIRED is handled by the caller (step-up). */
export function actionError(e) {
  const m = e?.message || "";
  const known = ["SECRET_KEY_REFUSED", "BAD_ENDPOINT", "BAD_PUBLISHABLE_KEY", "BAD_SYNC_EMAIL", "WEAK_SYNC_PASSWORD", "CONNECTION_NOT_ENABLED", "FORBIDDEN", "ORG_NOT_FOUND"];
  const hit = known.find((k) => m.includes(k));
  if (m.includes("org_connection_enable_requires_config") || m.includes("org_connection_data_api_config")) return "Configure the connection before enabling it.";
  if (hit === "FORBIDDEN") return "Only a Super Admin can do this.";
  if (hit) return m.split(":").slice(1).join(":").trim() || hit;
  return `The action failed (${m || "unknown error"}).`;
}
export const needsMfa = (e) => (e?.message || "").includes("MFA_REQUIRED");
