"use client";

// The combined System Dashboard (22 Dec 2026): the Super Admin home. Its Overview tab is the former System Dashboard
// (components/SystemDashboardScreen.js); the other tabs are the former Data Integration page. /data-integration
// redirects here, and ?tab=<key> opens a tab directly.

import CategoryMapPanel from "./CategoryMapPanel";
import SystemDashboardScreen from "./SystemDashboardScreen";
import FinancialGovernancePanel from "./FinancialGovernancePanel";
import WorkflowsPanel from "./WorkflowsPanel";
import { useCallback, useEffect, useMemo, useState } from "react";
import { RefreshCw, Settings2 } from "lucide-react";
import PageHeader from "./PageHeader";
import {
  DataSourceBar,
  DemoBanner,
  MfaNotice,
  MissingSourceNotice,
  StatusBadge,
} from "./DataSourceBar";
import { useAuth } from "../lib/auth";
import { apiRpc, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { WAREHOUSE_SYNC_WORKFLOW, dispatchWorkflow } from "../lib/workflows";
import { countFmt, dateTimeLabel, dayLabel, moneyExact } from "../lib/format";

const TABS = [
  { key: "overview", label: "Overview" },
  { key: "connections", label: "Connections & Sync" },
  { key: "batches", label: "Batches & Logs" },
  { key: "reconciliation", label: "Reconciliation" },
  { key: "mapping", label: "Category Mapping" },
  { key: "finance", label: "Financial Data & KPIs" },
  { key: "workflows", label: "Automation Workflows" },
];

export default function DataIntegrationScreen() {
  const { aal } = useAuth();
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [tab, setTab] = useState("overview");
  // A link can open a tab directly, e.g. /admin/dashboard?tab=connections (old /data-integration links land there).
  useEffect(() => {
    const wanted = new URLSearchParams(window.location.search).get("tab");
    if (wanted && TABS.some((t) => t.key === wanted)) setTab(wanted);
  }, []);
  const [demoStore, setDemoStore] = useState(() => createDemoStore(today));
  const [state, setState] = useState({ status: "loading", data: null, error: null, reconNote: "" });
  const [feedback, setFeedback] = useState({ tone: "", text: "" });
  const [busyKey, setBusyKey] = useState("");

  // Filters & review state
  const [batchOrg, setBatchOrg] = useState("ALL");
  const [quarantineFilter, setQuarantineFilter] = useState("open");
  const [notesById, setNotesById] = useState({});
  const [expandedQuarantine, setExpandedQuarantine] = useState(null);

  // Connection configuration form
  const [configOrg, setConfigOrg] = useState("");
  const [endpoint, setEndpoint] = useState("");
  const [publishableKey, setPublishableKey] = useState("");
  const [syncEmail, setSyncEmail] = useState("");
  const [syncPassword, setSyncPassword] = useState("");

  const loadData = useCallback(async () => {
    setState((prev) => ({ ...prev, status: "loading", error: null, reconNote: "" }));
    if (source === "demo") {
      setState({ status: "ready", data: demoStore, error: null, reconNote: "" });
      return;
    }
    try {
      const [organizations, connections, sourceSystems, checkpoints, batches, syncLogs, quarantine] =
        await Promise.all([
          apiSelect("v_organizations", { order: "org_key", ascending: true }),
          apiSelect("v_org_connections", { order: "org_key", ascending: true }),
          apiSelect("v_source_systems", { order: "source_system_key", ascending: true }),
          apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
          apiSelect("v_sync_batches", { order: "batch_id", ascending: false, limit: 100 }),
          apiSelect("v_sync_log", { order: "log_id", ascending: false, limit: 150 }),
          apiSelect("v_quarantine_masked", { order: "quarantine_id", ascending: false, limit: 150 }).catch(() =>
            apiSelect("v_quarantine", { order: "quarantine_id", ascending: false, limit: 150 })
          ),
        ]);

      // When new records last arrived per organization (database update 59). A sync that found nothing new moves
      // Last Success but not this, so the two together show whether data is really flowing (system review I-06).
      const freshness = await apiRpc("data_freshness_v1").catch(() => null);

      let reconciliation = [];
      let reconNote = "";
      try {
        reconciliation = await apiSelect("v_reconciliation", { order: "control_date", ascending: false, limit: 120 });
      } catch (rErr) {
        const exp = explainApiError(rErr, "Reconciliation");
        reconNote = exp?.text || "Reconciliation view unavailable.";
      }

      setState({
        status: "ready",
        data: { organizations, connections, sourceSystems, checkpoints, batches, syncLogs, quarantine, reconciliation, freshness },
        error: null,
        reconNote,
      });
    } catch (err) {
      setState({ status: "error", data: null, error: explainApiError(err, "The System Dashboard"), reconNote: "" });
    }
  }, [source, demoStore]);

  useEffect(() => {
    loadData();
  }, [loadData]);

  async function runAction(key, fn) {
    setBusyKey(key);
    setFeedback({ tone: "", text: "" });
    try {
      await fn();
    } catch (err) {
      const exp = explainApiError(err, "Integration action");
      setFeedback({ tone: "bad", text: exp?.text || "Action failed." });
    } finally {
      setBusyKey("");
    }
  }

  function handleSyncNow(orgCode) {
    return runAction(`sync-${orgCode}`, async () => {
      if (source === "demo") {
        const nowIso = new Date().toISOString();
        setDemoStore((prev) => ({
          ...prev,
          connections: prev.connections.map((c) =>
            c.org_code === orgCode ? { ...c, last_success_at: nowIso, last_check_at: nowIso, status: "ok" } : c
          ),
        }));
        setFeedback({ tone: "good", text: `Demo sync completed for ${orgCode}.` });
        return;
      }
      // The warehouse sync workflow is the one ingestion path (loader → warehouse → central): it reads every
      // connected organization, so this starts a sync for all of them, not only this row's.
      const { audited } = await dispatchWorkflow(WAREHOUSE_SYNC_WORKFLOW);
      setFeedback({
        tone: audited ? "good" : "bad",
        text: `Warehouse sync started for every connected organization (requested from ${orgCode}'s row). New data reaches the dashboards in a few minutes, when the central copy finishes.${
          audited ? "" : " It could not be recorded in Activity Logs."
        }`,
      });
    });
  }

  function handleToggleConnection(orgCode, nextEnabled) {
    return runAction(`toggle-${orgCode}`, async () => {
      if (source === "demo") {
        setDemoStore((prev) => ({
          ...prev,
          connections: prev.connections.map((c) =>
            c.org_code === orgCode
              ? { ...c, is_enabled: nextEnabled, status: nextEnabled ? "ok" : "paused" }
              : c
          ),
        }));
        setFeedback({ tone: "good", text: `${orgCode} connection ${nextEnabled ? "enabled" : "paused"} (demo).` });
        return;
      }
      await apiRpc("admin_set_connection_enabled", { p_org_code: orgCode, p_enabled: nextEnabled });
      setFeedback({ tone: "good", text: `${orgCode} connection ${nextEnabled ? "enabled" : "paused"}.` });
      await loadData();
    });
  }

  async function handleSaveConfig(e) {
    e.preventDefault();
    if (!configOrg) return;
    if (publishableKey.trim().startsWith("sb_secret_")) {
      setFeedback({ tone: "bad", text: "Secret keys are refused. Provide the organization's publishable key only." });
      return;
    }
    if (syncPassword.length < 16) {
      setFeedback({ tone: "bad", text: "Sync password must be at least 16 characters." });
      return;
    }
    await runAction(`cfg-${configOrg}`, async () => {
      if (source === "demo") {
        setFeedback({ tone: "good", text: `Saved demo connection settings for ${configOrg}.` });
        setConfigOrg("");
        setSyncPassword("");
        return;
      }
      await apiRpc("admin_configure_connection", {
        p_org_code: configOrg,
        p_endpoint: endpoint.trim(),
        p_publishable_key: publishableKey.trim(),
        p_sync_email: syncEmail.trim(),
        p_sync_password: syncPassword,
      });
      setFeedback({ tone: "good", text: `Connection configured for ${configOrg}. Password stored in Vault.` });
      setConfigOrg("");
      setEndpoint("");
      setPublishableKey("");
      setSyncEmail("");
      setSyncPassword("");
      await loadData();
    });
  }

  function handleReviewQuarantine(qId, action) {
    const note = (notesById[qId] || "").trim();
    if ((action === "resolve" || action === "discard") && note.length < 3) {
      setFeedback({ tone: "bad", text: "Enter a review note of at least 3 characters to resolve or discard." });
      return;
    }
    const statusMap = {
      resolve: "resolved",
      discard: "discarded",
      request_replay: "replay_requested",
      cancel_replay: "open",
    };
    return runAction(`q-${qId}-${action}`, async () => {
      if (source === "demo") {
        const nowIso = new Date().toISOString();
        setDemoStore((prev) => ({
          ...prev,
          quarantine: prev.quarantine.map((q) =>
            q.quarantine_id === qId
              ? {
                  ...q,
                  status: statusMap[action],
                  reviewed_at: action === "cancel_replay" ? null : nowIso,
                  review_note: note || q.review_note,
                }
              : q
          ),
        }));
        setFeedback({ tone: "good", text: `Quarantine #${qId} updated (${statusMap[action]}) in demo.` });
        return;
      }
      await apiRpc("admin_review_quarantine", {
        p_quarantine_id: qId,
        p_action: action,
        p_note: note || null,
      });
      setFeedback({ tone: "good", text: `Quarantine #${qId} updated.` });
      await loadData();
    });
  }

  const d = state.data;
  const filteredBatches = useMemo(() => {
    if (!d?.batches) return [];
    return d.batches.filter((b) => batchOrg === "ALL" || b.org_code === batchOrg);
  }, [d, batchOrg]);

  const filteredLogs = useMemo(() => {
    if (!d?.syncLogs) return [];
    return d.syncLogs.filter((l) => batchOrg === "ALL" || l.org_code === batchOrg);
  }, [d, batchOrg]);

  const filteredQuarantine = useMemo(() => {
    if (!d?.quarantine) return [];
    return d.quarantine.filter((q) => quarantineFilter === "all" || q.status === quarantineFilter);
  }, [d, quarantineFilter]);

  return (
    <>
      <PageHeader
        title="System Dashboard"
        subtitle="Whether every organization's data arrives on time and clean, with the connections, sync batches, quarantine review and reconciliation behind it"
      />

      <DataSourceBar
        source={source}
        setSource={setSource}
        note="Super Admin only · Secrets stay in Supabase Vault"
      />
      {source === "demo" ? (
        <DemoBanner actionNote="admin actions update local preview state only" />
      ) : null}
      <MfaNotice aal={aal} source={source} />

      {feedback.text ? (
        <div className={`card feedback ${feedback.tone}`} role="status">
          {feedback.text}
        </div>
      ) : null}

      <div className="olap-tabs" role="tablist" aria-label="Integration sections">
        {TABS.map((t) => (
          <button
            key={t.key}
            type="button"
            role="tab"
            aria-selected={tab === t.key}
            className={tab === t.key ? "on" : ""}
            onClick={() => setTab(t.key)}
          >
            {t.label}
          </button>
        ))}
      </div>

      {/* The Overview tab loads its own data, so the detail tabs' loading and error notes stay off it. */}
      {tab === "overview" ? <SystemDashboardScreen source={source} setSource={setSource} onOpenTab={setTab} /> : null}

      {tab !== "overview" && state.status === "loading" ? <p className="muted">Loading integration status…</p> : null}

      {tab !== "overview" && state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load integration data."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" && d ? (
        <>
          {tab === "connections" ? (
            <>
              <section className="card">
                <div className="section-head">
                  <h2>Organization Connections &amp; Source Systems</h2>
                  <button type="button" className="ghost olap-small-btn" onClick={loadData}>
                    <RefreshCw size={14} aria-hidden="true" /> Refresh
                  </button>
                </div>
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Org</th>
                        <th>Source System</th>
                        <th>Connection</th>
                        <th>Schedule</th>
                        <th>Last Success</th>
                        <th title="The last time a sync brought new records from this organization">New data</th>
                        <th>Actions</th>
                      </tr>
                    </thead>
                    <tbody>
                      {(d.organizations || []).map((org) => {
                        const conn = (d.connections || []).find((c) => c.org_code === org.org_code);
                        const sys = (d.sourceSystems || []).find((s) => s.org_code === org.org_code);
                        const pending = org.registry_status === "pending";
                        return (
                          <tr key={org.org_code}>
                            <td>
                              <strong>{org.org_name}</strong>{" "}
                              <span className="muted small">({org.org_code})</span>
                            </td>
                            <td>
                              {sys ? (
                                <>
                                  {sys.system_code}{" "}
                                  <span className="muted small">v{sys.contract_version}</span>
                                </>
                              ) : (
                                <span className="muted">None (pending)</span>
                              )}
                            </td>
                            <td>
                              {pending ? (
                                <span className="muted small">Blocked while pending</span>
                              ) : (
                                <StatusBadge value={conn?.status || "never_synced"} />
                              )}
                            </td>
                            <td>{conn ? `${conn.schedule_minutes} min` : "–"}</td>
                            <td>{conn?.last_success_at ? dateTimeLabel(conn.last_success_at) : "Never"}</td>
                            <td>
                              {(() => {
                                const f = Array.isArray(d.freshness) ? d.freshness.find((r) => r.org_code === org.org_code) : null;
                                if (!f) return <span className="muted small">–</span>;
                                return (
                                  <>
                                    {f.newest_data_at ? dateTimeLabel(f.newest_data_at) : "None yet"}
                                    {f.newest_sales_at ? <div className="muted small">Sales: {dateTimeLabel(f.newest_sales_at)}</div> : null}
                                  </>
                                );
                              })()}
                            </td>
                            <td>
                              {pending ? (
                                <span className="muted small">Approve in D9 first</span>
                              ) : (
                                <div className="olap-row">
                                  <button
                                    type="button"
                                    className="olap-small-btn"
                                    disabled={!conn?.is_enabled || busyKey === `sync-${org.org_code}`}
                                    onClick={() => handleSyncNow(org.org_code)}
                                  >
                                    Sync now
                                  </button>
                                  <button
                                    type="button"
                                    className="ghost olap-small-btn"
                                    disabled={busyKey === `toggle-${org.org_code}`}
                                    onClick={() => handleToggleConnection(org.org_code, !conn?.is_enabled)}
                                  >
                                    {conn?.is_enabled ? "Pause" : "Enable"}
                                  </button>
                                  <button
                                    type="button"
                                    className="ghost olap-small-btn"
                                    onClick={() => setConfigOrg(org.org_code)}
                                  >
                                    <Settings2 size={14} aria-hidden="true" /> Configure
                                  </button>
                                </div>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              </section>

              {configOrg ? (
                <section className="card">
                  <div className="section-head">
                    <h2>Configure Connection: {configOrg}</h2>
                    <button type="button" className="ghost olap-small-btn" onClick={() => setConfigOrg("")}>
                      Close
                    </button>
                  </div>
                  <form className="form-grid" onSubmit={handleSaveConfig}>
                    <label>
                      Supabase Project URL
                      <input
                        type="url"
                        placeholder="https://xxxxxxxxxxxxxxxxxxxx.supabase.co"
                        value={endpoint}
                        onChange={(e) => setEndpoint(e.target.value)}
                        required
                      />
                    </label>
                    <label>
                      Publishable (anon) key
                      <input
                        type="text"
                        placeholder="sb_publishable_... or eyJ..."
                        value={publishableKey}
                        onChange={(e) => setPublishableKey(e.target.value)}
                        required
                      />
                    </label>
                    <label>
                      Sync user email
                      <input
                        type="email"
                        placeholder="omnispace-sync@example.com"
                        value={syncEmail}
                        onChange={(e) => setSyncEmail(e.target.value)}
                        required
                      />
                    </label>
                    <label>
                      Sync user password (stored in Vault; min 16 chars)
                      <input
                        type="password"
                        value={syncPassword}
                        onChange={(e) => setSyncPassword(e.target.value)}
                        minLength={16}
                        required
                      />
                    </label>
                    <div className="olap-row">
                      <button type="submit" disabled={busyKey === `cfg-${configOrg}`}>
                        Save to Vault
                      </button>
                    </div>
                  </form>
                </section>
              ) : null}

              <section className="card">
                <div className="section-head">
                  <h2>Entity Checkpoints</h2>
                  <span className="muted small">Composite cursor (updated_at, key)</span>
                </div>
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Org</th>
                        <th>System</th>
                        <th>Entity</th>
                        <th>Cursor Updated At</th>
                        <th>Last Success</th>
                        <th className="r">Batch</th>
                      </tr>
                    </thead>
                    <tbody>
                      {(d.checkpoints || []).map((cp, i) => (
                        <tr key={`${cp.org_code}-${cp.entity}-${i}`}>
                          <td>{cp.org_code}</td>
                          <td>{cp.system_code}</td>
                          <td><code>{cp.entity}</code></td>
                          <td>{dateTimeLabel(cp.cursor_updated_at)}</td>
                          <td>{dateTimeLabel(cp.last_success_at)}</td>
                          <td className="r">#{cp.last_batch_id ?? "–"}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </section>
            </>
          ) : null}

          {tab === "batches" ? (
            <>
              <div className="olap-toolbar">
                <label className="olap-inline small">
                  Organization
                  <select value={batchOrg} onChange={(e) => setBatchOrg(e.target.value)}>
                    <option value="ALL">All</option>
                    {(d.organizations || []).map((o) => (
                      <option key={o.org_code} value={o.org_code}>
                        {o.org_code}
                      </option>
                    ))}
                  </select>
                </label>
              </div>

              <section className="card">
                <div className="section-head">
                  <h2>Sync Batches</h2>
                </div>
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Batch</th>
                        <th>Org</th>
                        <th>Entity</th>
                        <th>Type</th>
                        <th>Status</th>
                        <th className="r">Received</th>
                        <th className="r">Accepted</th>
                        <th className="r">Rejected</th>
                        <th>Finished</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredBatches.map((b) => (
                        <tr key={b.batch_id}>
                          <td>#{b.batch_id}</td>
                          <td>{b.org_code}</td>
                          <td><code>{b.entity}</code></td>
                          <td>{b.run_type}</td>
                          <td><StatusBadge value={b.status} /></td>
                          <td className="r">{countFmt(b.records_received)}</td>
                          <td className="r">{countFmt(b.records_accepted)}</td>
                          <td className="r">{countFmt(b.records_rejected)}</td>
                          <td>{dateTimeLabel(b.finished_at || b.started_at || b.queued_at)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </section>

              <section className="card">
                <div className="section-head">
                  <h2>Recent Sync Log</h2>
                </div>
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Time</th>
                        <th>Org</th>
                        <th>Batch</th>
                        <th>Level</th>
                        <th>Event</th>
                        <th>Message</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredLogs.map((l) => (
                        <tr key={l.log_id}>
                          <td>{dateTimeLabel(l.logged_at)}</td>
                          <td>{l.org_code}</td>
                          <td>#{l.batch_id ?? "–"}</td>
                          <td><StatusBadge value={l.level} /></td>
                          <td><code>{l.event}</code></td>
                          <td className="wrap-cell">{l.message}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </section>
            </>
          ) : null}

          {tab === "quarantine" ? (
            <section className="card">
              <div className="section-head">
                <h2>Quarantine Review</h2>
                <div className="olap-seg" role="group" aria-label="Quarantine status filter">
                  {["open", "replay_requested", "resolved", "discarded", "all"].map((st) => (
                    <button
                      key={st}
                      type="button"
                      className={quarantineFilter === st ? "on" : ""}
                      onClick={() => setQuarantineFilter(st)}
                    >
                      {st.replace(/_/g, " ")}
                    </button>
                  ))}
                </div>
              </div>

              {filteredQuarantine.length ? (
                <div className="stack-list">
                  {filteredQuarantine.map((q) => (
                    <article key={q.quarantine_id} className="quarantine-item">
                      <div className="olap-row">
                        <strong>
                          #{q.quarantine_id} · {q.org_code} · <code>{q.entity}</code> · {q.source_record_key}
                        </strong>
                        <StatusBadge value={q.status} />
                        <span className="olap-spacer" />
                        <span className="muted small">Received {dateTimeLabel(q.received_at)}</span>
                      </div>
                      <p className="small">
                        <strong>Reasons:</strong>{" "}
                        {Array.isArray(q.reasons) ? q.reasons.join(", ") : JSON.stringify(q.reasons)}
                      </p>
                      {q.review_note ? (
                        <p className="muted small">
                          <strong>Review note:</strong> {q.review_note}
                        </p>
                      ) : null}
                      <div className="olap-row">
                        <button
                          type="button"
                          className="ghost olap-small-btn"
                          onClick={() =>
                            setExpandedQuarantine(expandedQuarantine === q.quarantine_id ? null : q.quarantine_id)
                          }
                        >
                          {expandedQuarantine === q.quarantine_id ? "Hide payload" : "Inspect payload"}
                        </button>
                        {q.status === "open" ? (
                          <>
                            <input
                              type="text"
                              className="inline-note"
                              placeholder="Review note (min 3 chars for resolve/discard)"
                              value={notesById[q.quarantine_id] || ""}
                              onChange={(e) =>
                                setNotesById((prev) => ({ ...prev, [q.quarantine_id]: e.target.value }))
                              }
                            />
                            <button
                              type="button"
                              className="olap-small-btn"
                              disabled={busyKey === `q-${q.quarantine_id}-request_replay`}
                              onClick={() => handleReviewQuarantine(q.quarantine_id, "request_replay")}
                            >
                              Request replay
                            </button>
                            <button
                              type="button"
                              className="ghost olap-small-btn"
                              disabled={busyKey === `q-${q.quarantine_id}-resolve`}
                              onClick={() => handleReviewQuarantine(q.quarantine_id, "resolve")}
                            >
                              Resolve
                            </button>
                            <button
                              type="button"
                              className="ghost olap-small-btn"
                              disabled={busyKey === `q-${q.quarantine_id}-discard`}
                              onClick={() => handleReviewQuarantine(q.quarantine_id, "discard")}
                            >
                              Discard
                            </button>
                          </>
                        ) : q.status === "replay_requested" ? (
                          <button
                            type="button"
                            className="ghost olap-small-btn"
                            disabled={busyKey === `q-${q.quarantine_id}-cancel_replay`}
                            onClick={() => handleReviewQuarantine(q.quarantine_id, "cancel_replay")}
                          >
                            Cancel replay
                          </button>
                        ) : null}
                      </div>
                      {expandedQuarantine === q.quarantine_id ? (
                        <pre className="json-box">{JSON.stringify(q.payload, null, 2)}</pre>
                      ) : null}
                    </article>
                  ))}
                </div>
              ) : (
                <p className="muted small">No quarantine records matching this status.</p>
              )}
            </section>
          ) : null}

          {tab === "reconciliation" ? (
            <section className="card">
              <div className="section-head">
                <h2>Daily Control Total Reconciliation</h2>
                <span className="muted small">Manila business date · tolerance PHP 1.00 (D12)</span>
              </div>
              {state.reconNote ? (
                <p className="muted">{state.reconNote}</p>
              ) : (d.reconciliation || []).length ? (
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Date</th>
                        <th>Org</th>
                        <th>Status</th>
                        <th className="r">Control Lines</th>
                        <th className="r">Loaded Lines</th>
                        <th className="r">Control Sales</th>
                        <th className="r">Loaded Sales</th>
                        <th className="r">Diff (PHP)</th>
                      </tr>
                    </thead>
                    <tbody>
                      {d.reconciliation.map((r, i) => (
                        <tr key={`${r.org_code}-${r.control_date}-${i}`}>
                          <td>{dayLabel(r.control_date)}</td>
                          <td>{r.org_code}</td>
                          <td><StatusBadge value={r.status} /></td>
                          <td className="r">{countFmt(r.control_lines)}</td>
                          <td className="r">{countFmt(r.loaded_lines)}</td>
                          <td className="r">{moneyExact(r.control_net_sales)}</td>
                          <td className="r">{moneyExact(r.loaded_net_sales)}</td>
                          <td className={`r ${r.status === "mismatch" ? "error" : ""}`}>
                            {moneyExact(r.diff_net_sales)}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : (
                <p className="muted small">No reconciliation checks recorded yet.</p>
              )}
            </section>
          ) : null}
          {tab === "mapping" && source !== "demo" ? <CategoryMapPanel /> : null}
          {tab === "finance" && source !== "demo" ? <FinancialGovernancePanel organizations={d?.organizations || []} /> : null}
          {tab === "workflows" && source !== "demo" ? <WorkflowsPanel /> : null}
        </>
      ) : null}
    </>
  );
}
