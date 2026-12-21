"use client";

import { getSupabase } from "./supabase";

// The warehouse sync workflow (loader → warehouse); central-sync starts by itself when it finishes, so one dispatch
// brings new data from every connected organization into the central warehouse.
export const WAREHOUSE_SYNC_WORKFLOW = "warehouse-sync.yml";

async function authHeaders() {
  const { data: sess } = await getSupabase().auth.getSession();
  const token = sess?.session?.access_token || "";
  return { Authorization: `Bearer ${token}` };
}

// Lists the workflows the app may start, with each one's latest run (server route app/api/admin/workflows).
export async function listWorkflows() {
  const res = await fetch("/api/admin/workflows", { headers: await authHeaders() });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
  return json;
}

// Starts one workflow on main (the server ignores any other branch) and returns { ok, audited }.
export async function dispatchWorkflow(workflowId) {
  const res = await fetch("/api/admin/workflows", {
    method: "POST",
    headers: { "Content-Type": "application/json", ...(await authHeaders()) },
    body: JSON.stringify({ workflowId }),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
  return { ok: true, audited: json.audited !== false };
}
