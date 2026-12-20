"use client";

import { useCallback, useEffect, useState } from "react";
import { ExternalLink, Play, RefreshCw } from "lucide-react";
import { Badge, CardHead } from "./ui";
import { getSupabase } from "../lib/supabase";
import { dateTimeLabel } from "../lib/format";

function runBadge(run) {
  if (!run) return { label: "Never run", tone: "neutral" };
  if (run.status === "completed") {
    if (run.conclusion === "success") return { label: "Succeeded", tone: "success" };
    if (run.conclusion === "cancelled") return { label: "Cancelled", tone: "neutral" };
    return { label: run.conclusion || "Failed", tone: "danger" };
  }
  return { label: run.status === "in_progress" ? "Running" : "Queued", tone: "info" };
}

/**
 * Super Admin panel to view and dispatch GitHub Actions workflows directly from Data Integration.
 */
export default function WorkflowsPanel() {
  const [state, setState] = useState({ status: "loading", configured: false, repo: "", workflows: [], error: "" });
  const [busyId, setBusyId] = useState("");
  const [notice, setNotice] = useState({ tone: "", text: "" });

  const load = useCallback(async () => {
    setState((s) => ({ ...s, status: "loading", error: "" }));
    try {
      const { data: sess } = await getSupabase().auth.getSession();
      const token = sess?.session?.access_token || "";
      const res = await fetch("/api/admin/workflows", {
        headers: { Authorization: `Bearer ${token}` },
      });
      const json = await res.json();
      if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
      setState({
        status: "ready",
        configured: Boolean(json.configured),
        repo: json.repo || "",
        workflows: json.workflows || [],
        error: "",
      });
    } catch (err) {
      setState((s) => ({ ...s, status: "error", error: err.message || "Could not load workflows." }));
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  async function triggerWorkflow(workflowId, name) {
    setBusyId(workflowId);
    setNotice({ tone: "", text: "" });
    try {
      const { data: sess } = await getSupabase().auth.getSession();
      const token = sess?.session?.access_token || "";
      const res = await fetch("/api/admin/workflows", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${token}`,
        },
        body: JSON.stringify({ workflowId, ref: "main" }),
      });
      const json = await res.json();
      if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
      setNotice({ tone: "success", text: `${name} dispatched on main. Refresh in a few seconds to see the run status.` });
      setTimeout(load, 2500);
    } catch (err) {
      setNotice({ tone: "error", text: err.message || "Could not dispatch workflow." });
    } finally {
      setBusyId("");
    }
  }

  return (
    <section className="card">
      <CardHead
        title="Automation Workflows"
        subtitle={state.repo ? `GitHub Actions · ${state.repo}` : "Run sync and forecast jobs directly from Super Admin"}
        action={
          <button type="button" className="btn btn-secondary" onClick={load} disabled={state.status === "loading"}>
            <RefreshCw size={15} aria-hidden="true" /> Refresh
          </button>
        }
      />

      {state.status === "error" ? (
        <p className="form-error" role="alert">
          {state.error}
        </p>
      ) : null}

      {notice.text ? (
        <p className={notice.tone === "error" ? "form-error mb-3" : "info-banner mb-3"} role="status">
          {notice.text}
        </p>
      ) : null}

      {state.status === "ready" && !state.configured ? (
        <div className="info-banner mb-3">
          <span>
            <strong>Setup required to trigger from this screen:</strong> Add a server-side environment variable{" "}
            <code>GITHUB_ACTIONS_TOKEN</code> (a GitHub Fine-Grained PAT with <em>Actions: Read and write</em> on{" "}
            <code>{state.repo}</code>) to <code>.env.local</code> and Vercel Environment Variables, then redeploy.
          </span>
        </div>
      ) : null}

      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Workflow</th>
              <th>Latest run</th>
              <th>Updated</th>
              <th className="r">Actions</th>
            </tr>
          </thead>
          <tbody>
            {(state.workflows || []).map((wf) => {
              const badge = runBadge(wf.latestRun);
              return (
                <tr key={wf.id}>
                  <td>
                    <strong>{wf.name}</strong>
                    <small>{wf.description}</small>
                  </td>
                  <td>
                    <Badge tone={badge.tone}>{badge.label}</Badge>
                    {wf.latestRun?.html_url ? (
                      <small>
                        <a href={wf.latestRun.html_url} target="_blank" rel="noreferrer" className="table-link">
                          View on GitHub <ExternalLink size={12} aria-hidden="true" style={{ verticalAlign: "middle" }} />
                        </a>
                      </small>
                    ) : null}
                  </td>
                  <td>{wf.latestRun?.updated_at ? dateTimeLabel(wf.latestRun.updated_at) : "–"}</td>
                  <td className="r">
                    <button
                      type="button"
                      className="btn btn-primary"
                      disabled={!state.configured || busyId === wf.id}
                      onClick={() => triggerWorkflow(wf.id, wf.name)}
                    >
                      <Play size={14} aria-hidden="true" /> {busyId === wf.id ? "Starting…" : "Run now"}
                    </button>
                  </td>
                </tr>
              );
            })}
            {state.status === "loading" && !state.workflows.length ? (
              <tr>
                <td colSpan={4} className="muted">
                  Loading workflows…
                </td>
              </tr>
            ) : null}
          </tbody>
        </table>
      </div>
    </section>
  );
}
