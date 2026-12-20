"use client";

import { useCallback, useEffect, useState } from "react";
import { AlertTriangle, ShieldCheck } from "lucide-react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner, MfaNotice, MissingSourceNotice, StatusBadge } from "./DataSourceBar";
import { useAuth } from "../lib/auth";
import { ROLES } from "../lib/config";
import { apiRpc, apiSelect, explainApiError } from "../lib/platform";
import { dateTimeLabel } from "../lib/format";

export default function GovernanceScreen() {
  const { role, aal } = useAuth();
  const [source, setSource] = useState("warehouse");
  const [tab, setTab] = useState("dq"); // dq | risk
  const [state, setState] = useState({ status: "loading", issues: [], risks: [], controls: [], summary: null, error: null });
  const [newIssue, setNewIssue] = useState({ org_code: "PSG", source_type: "quarantine", title: "", description: "", severity: "high", affected_count: 0, due_date: "" });
  const [newRisk, setNewRisk] = useState({ org_code: "", title: "", category: "data_integrity", likelihood: 3, impact: 4, mitigation_plan: "" });
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState({ tone: "", text: "" });

  const isAdmin = role === ROLES.SUPER_ADMIN;

  const load = useCallback(async () => {
    setState((s) => ({ ...s, status: "loading", error: null }));
    if (source === "demo") {
      setState({
        status: "ready",
        issues: [
          { issue_id: 1, org_code: "PSG", source_type: "quarantine", title: "22,458 withheld/quarantined order lines", description: "Investigate source contract mismatch on withheld lines.", severity: "high", affected_count: 22458, status: "open", owner_name: "Super Admin", due_date: null, created_at: new Date().toISOString() },
        ],
        risks: [
          { risk_id: 1, org_code: null, title: "Contract v1.4 missing supplier & pre-order fields", category: "data_integrity", likelihood: 3, impact: 4, score: 12, status: "open", mitigation_plan: "Request v1.4 payload fields via Collaboration -> Data Requests." },
        ],
        controls: [
          { control_id: 1, control_code: "MFA_SUPER_ADMIN", title: "Require TOTP MFA (aal2) for Super Admin writes", status: "pass", evidence: "Enforced via app.admin_gate().", last_checked_at: new Date().toISOString() },
          { control_id: 2, control_code: "TENANT_RLS", title: "Database-enforced organization isolation (RLS)", status: "pass", evidence: "Enforced via app.can_access_org().", last_checked_at: new Date().toISOString() },
        ],
        summary: { total_controls: 2, passed_controls: 2, warning_controls: 0, failed_controls: 0, compliance_score_pct: 100 },
        error: null,
      });
      return;
    }
    try {
      const [issues, risks, controls, summaryRows] = await Promise.all([
        apiSelect("v_dq_issues", { order: "created_at", ascending: false, limit: 100 }),
        apiSelect("v_risk_register", { order: "score", ascending: false, limit: 100 }),
        apiSelect("v_control_checks", { order: "control_code", ascending: true, limit: 100 }),
        apiSelect("v_compliance_summary", { limit: 1 }),
      ]);
      setState({
        status: "ready",
        issues: issues || [],
        risks: risks || [],
        controls: controls || [],
        summary: summaryRows?.[0] || null,
        error: null,
      });
    } catch (err) {
      setState({ status: "error", issues: [], risks: [], controls: [], summary: null, error: explainApiError(err, "Quality & Risk") });
    }
  }, [source]);

  useEffect(() => {
    load();
  }, [load]);

  async function createIssue(e) {
    e.preventDefault();
    setBusy(true);
    setFeedback({ tone: "", text: "" });
    try {
      await apiRpc("admin_create_dq_issue", {
        p_org_code: newIssue.org_code,
        p_source_type: newIssue.source_type,
        p_title: newIssue.title,
        p_description: newIssue.description,
        p_severity: newIssue.severity,
        p_affected_count: Number(newIssue.affected_count) || 0,
        p_due_date: newIssue.due_date || null,
      });
      setNewIssue((s) => ({ ...s, title: "", description: "", affected_count: 0, due_date: "" }));
      setFeedback({ tone: "good", text: "Data quality issue logged." });
      await load();
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Create issue")?.text || "Failed to log issue." });
    } finally {
      setBusy(false);
    }
  }

  async function resolveIssue(issueId, nextStatus) {
    setBusy(true);
    try {
      await apiRpc("admin_update_dq_issue", { p_issue_id: issueId, p_status: nextStatus });
      setFeedback({ tone: "good", text: `Issue marked ${nextStatus}.` });
      await load();
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Update issue")?.text || "Update failed." });
    } finally {
      setBusy(false);
    }
  }

  async function updateRiskStatus(riskId, nextStatus) {
    if (source === "demo") {
      setState((s) => ({
        ...s,
        risks: s.risks.map((r) => (r.risk_id === riskId ? { ...r, status: nextStatus } : r)),
      }));
      return;
    }
    try {
      await apiRpc("admin_update_risk_item", { p_risk_id: riskId, p_status: nextStatus });
      setFeedback({ tone: "good", text: "Risk status updated." });
      await loadData();
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Update risk")?.text || "Failed to update risk." });
    }
  }

  async function createRisk(e) {
    e.preventDefault();
    setBusy(true);
    setFeedback({ tone: "", text: "" });
    try {
      await apiRpc("admin_create_risk_item", {
        p_org_code: newRisk.org_code || null,
        p_title: newRisk.title,
        p_category: newRisk.category,
        p_likelihood: Number(newRisk.likelihood),
        p_impact: Number(newRisk.impact),
        p_mitigation_plan: newRisk.mitigation_plan || null,
      });
      setNewRisk((s) => ({ ...s, title: "", mitigation_plan: "" }));
      setFeedback({ tone: "good", text: "Risk added to register." });
      await load();
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Create risk")?.text || "Failed to add risk." });
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <PageHeader
        title="Data Quality & Risk Compliance"
        subtitle="Track quarantine/reconciliation issues with owners and monitor compliance controls"
      />
      <DataSourceBar source={source} setSource={setSource} note="Writes require Super Admin MFA (aal2)" />
      {source === "demo" ? <DemoBanner actionNote="changes are simulated locally" /> : null}
      {isAdmin ? <MfaNotice aal={aal} source={source} /> : null}

      {feedback.text ? <div className={`card feedback ${feedback.tone}`} role="status">{feedback.text}</div> : null}

      <div className="olap-tabs" role="tablist">
        <button type="button" role="tab" aria-selected={tab === "dq"} className={tab === "dq" ? "on" : ""} onClick={() => setTab("dq")}>
          Data Quality Issues ({state.issues.length})
        </button>
        <button type="button" role="tab" aria-selected={tab === "risk"} className={tab === "risk" ? "on" : ""} onClick={() => setTab("risk")}>
          Risk &amp; Compliance ({state.summary ? `${state.summary.compliance_score_pct}%` : "–"})
        </button>
      </div>

      {state.status === "loading" ? <p className="muted">Loading governance data…</p> : null}
      {state.status === "error" ? (
        state.error?.kind === "missing" ? <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} /> :
        <section className="card"><p className="error">{state.error?.text || "Could not load governance data."}</p></section>
      ) : null}

      {state.status === "ready" && tab === "dq" ? (
        <section className="card">
          <div className="section-head">
            <h2><AlertTriangle size={16} aria-hidden="true" style={{ verticalAlign: "text-bottom", marginRight: "6px" }} />Data Quality Issues</h2>
          </div>
          <div className="scroll">
            <table>
              <thead>
                <tr><th>Org</th><th>Issue</th><th>Severity</th><th>Affected</th><th>Status</th><th>Due</th><th>Actions</th></tr>
              </thead>
              <tbody>
                {state.issues.map((i) => (
                  <tr key={i.issue_id}>
                    <td><strong>{i.org_code}</strong></td>
                    <td>
                      <div><strong>{i.title}</strong></div>
                      <div className="muted small">{i.source_type} · {i.description}</div>
                    </td>
                    <td><StatusBadge value={i.severity === "critical" || i.severity === "high" ? "error" : "warning"} label={i.severity} /></td>
                    <td>{Number(i.affected_count || 0).toLocaleString()}</td>
                    <td><StatusBadge value={i.status === "resolved" ? "ok" : "warning"} label={i.status} /></td>
                    <td>{i.due_date || "–"}</td>
                    <td>
                      {isAdmin && source !== "demo" && i.status !== "resolved" ? (
                        <div className="olap-row" style={{ gap: "6px" }}>
                          {i.status === "open" ? (
                            <button type="button" className="btn btn-secondary" disabled={busy} onClick={() => resolveIssue(i.issue_id, "investigating")}>Investigate</button>
                          ) : null}
                          <button type="button" className="btn btn-primary" disabled={busy} onClick={() => resolveIssue(i.issue_id, "resolved")}>Resolve</button>
                        </div>
                      ) : "–"}
                    </td>
                  </tr>
                ))}
                {!state.issues.length ? <tr><td colSpan={7} className="muted">No open data quality issues.</td></tr> : null}
              </tbody>
            </table>
          </div>

          {isAdmin && source !== "demo" ? (
            <form onSubmit={createIssue} className="mt-4">
              <h3>Log Data Quality Issue</h3>
              <div className="olap-row mt-2" style={{ gap: "8px", flexWrap: "wrap" }}>
                <select value={newIssue.org_code} onChange={(e) => setNewIssue((s) => ({ ...s, org_code: e.target.value }))}>
                  <option value="PSG">PSG</option><option value="KPOP">KPOP</option><option value="ZPU">ZPU</option>
                </select>
                <select value={newIssue.source_type} onChange={(e) => setNewIssue((s) => ({ ...s, source_type: e.target.value }))}>
                  <option value="quarantine">Quarantine</option>
                  <option value="reconciliation">Reconciliation</option>
                  <option value="freshness">Freshness</option>
                  <option value="manual">Manual</option>
                </select>
                <select value={newIssue.severity} onChange={(e) => setNewIssue((s) => ({ ...s, severity: e.target.value }))}>
                  <option value="critical">Critical</option><option value="high">High</option><option value="medium">Medium</option><option value="low">Low</option>
                </select>
                <input type="number" min={0} placeholder="Affected rows" value={newIssue.affected_count} onChange={(e) => setNewIssue((s) => ({ ...s, affected_count: e.target.value }))} style={{ width: "120px" }} />
                <input type="date" aria-label="Due date" value={newIssue.due_date} onChange={(e) => setNewIssue((s) => ({ ...s, due_date: e.target.value }))} />
              </div>
              <input type="text" placeholder="Issue title" value={newIssue.title} onChange={(e) => setNewIssue((s) => ({ ...s, title: e.target.value }))} required className="mt-2" style={{ width: "100%" }} />
              <textarea rows={2} placeholder="Description / root cause…" value={newIssue.description} onChange={(e) => setNewIssue((s) => ({ ...s, description: e.target.value }))} required className="mt-2" style={{ width: "100%" }} />
              <button type="submit" className="btn btn-primary mt-2" disabled={busy}>Log Issue</button>
            </form>
          ) : null}
        </section>
      ) : null}

      {state.status === "ready" && tab === "risk" ? (
        <div className="grid-2" style={{ alignItems: "start" }}>
          <section className="card">
            <div className="section-head">
              <h2><ShieldCheck size={16} aria-hidden="true" /> Compliance Score: {state.summary ? `${state.summary.compliance_score_pct}%` : "–"}</h2>
            </div>
            <div className="scroll">
              <table>
                <thead><tr><th>Control</th><th>Status</th><th>Checked</th></tr></thead>
                <tbody>
                  {state.controls.map((c) => (
                    <tr key={c.control_id}>
                      <td>
                        <div><strong>{c.title}</strong></div>
                        <div className="muted small"><code>{c.control_code}</code> · {c.evidence}</div>
                      </td>
                      <td><StatusBadge value={c.status === "pass" ? "ok" : c.status === "warn" ? "warning" : "error"} label={c.status} /></td>
                      <td className="small">{dateTimeLabel(c.last_checked_at)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <section className="card">
            <div className="section-head"><h2>Risk Register ({state.risks.length})</h2></div>
            <div className="scroll">
              <table>
                <thead><tr><th>Scope</th><th>Risk</th><th>Score</th><th>Status</th></tr></thead>
                <tbody>
                  {state.risks.map((r) => (
                    <tr key={r.risk_id}>
                      <td><strong>{r.org_code || "ALL"}</strong></td>
                      <td>
                        <div><strong>{r.title}</strong></div>
                        <div className="muted small">{r.category} · {r.mitigation_plan || "No mitigation yet"}</div>
                      </td>
                      <td><strong>{r.score}</strong> <span className="muted small">({r.likelihood}×{r.impact})</span></td>
                      <td>
                        <StatusBadge value={r.status === "closed" ? "ok" : "warning"} label={r.status} />
                        {isAdmin ? (
                          <div className="olap-row mt-1" style={{ gap: "4px" }}>
                            {r.status !== "mitigating" ? (
                              <button type="button" className="ghost olap-small-btn" onClick={() => updateRiskStatus(r.risk_id, "mitigating")}>
                                Mitigate
                              </button>
                            ) : null}
                            {r.status !== "closed" ? (
                              <button type="button" className="ghost olap-small-btn" onClick={() => updateRiskStatus(r.risk_id, "closed")}>
                                Close
                              </button>
                            ) : (
                              <button type="button" className="ghost olap-small-btn" onClick={() => updateRiskStatus(r.risk_id, "open")}>
                                Reopen
                              </button>
                            )}
                          </div>
                        ) : null}
                      </td>
                    </tr>
                  ))}
                  {!state.risks.length ? <tr><td colSpan={4} className="muted">No risks registered.</td></tr> : null}
                </tbody>
              </table>
            </div>

            {isAdmin && source !== "demo" ? (
              <form onSubmit={createRisk} className="mt-4">
                <h3>Add Risk</h3>
                <div className="olap-row mt-2" style={{ gap: "8px", flexWrap: "wrap" }}>
                  <select value={newRisk.org_code} onChange={(e) => setNewRisk((s) => ({ ...s, org_code: e.target.value }))}>
                    <option value="">All Orgs</option><option value="PSG">PSG</option><option value="KPOP">KPOP</option><option value="ZPU">ZPU</option>
                  </select>
                  <select value={newRisk.category} onChange={(e) => setNewRisk((s) => ({ ...s, category: e.target.value }))}>
                    <option value="data_integrity">Data Integrity</option>
                    <option value="security">Security</option>
                    <option value="compliance">Compliance</option>
                    <option value="availability">Availability</option>
                    <option value="operational">Operational</option>
                  </select>
                  <label className="small">L <input type="number" min={1} max={5} value={newRisk.likelihood} onChange={(e) => setNewRisk((s) => ({ ...s, likelihood: e.target.value }))} style={{ width: "54px" }} /></label>
                  <label className="small">I <input type="number" min={1} max={5} value={newRisk.impact} onChange={(e) => setNewRisk((s) => ({ ...s, impact: e.target.value }))} style={{ width: "54px" }} /></label>
                </div>
                <input type="text" placeholder="Risk title" value={newRisk.title} onChange={(e) => setNewRisk((s) => ({ ...s, title: e.target.value }))} required className="mt-2" style={{ width: "100%" }} />
                <input type="text" placeholder="Mitigation plan" value={newRisk.mitigation_plan} onChange={(e) => setNewRisk((s) => ({ ...s, mitigation_plan: e.target.value }))} className="mt-2" style={{ width: "100%" }} />
                <button type="submit" className="btn btn-primary mt-2" disabled={busy}>Add Risk</button>
              </form>
            ) : null}
          </section>
        </div>
      ) : null}
    </>
  );
}
