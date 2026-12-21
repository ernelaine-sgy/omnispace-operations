"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { Download, RefreshCw } from "lucide-react";
import PageHeader from "./PageHeader";
import {
  DataSourceBar,
  DemoBanner,
  MissingSourceNotice,
  StatusBadge,
} from "./DataSourceBar";
import {
  EXPORT_NOT_AUDITED,
  apiSelect,
  downloadCsv,
  explainApiError,
  logExportEvent,
  manilaToday,
  toCsv,
} from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { dateTimeLabel } from "../lib/format";

export default function ActivityLogsScreen() {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [state, setState] = useState({ status: "loading", logs: [], orgs: [], error: null });
  const [search, setSearch] = useState("");
  const [resultFilter, setResultFilter] = useState("ALL");
  const [actorFilter, setActorFilter] = useState("ALL");
  const [expandedId, setExpandedId] = useState(null);
  const [auditWarn, setAuditWarn] = useState(false);

  const loadLogs = useCallback(async () => {
    setState((prev) => ({ ...prev, status: "loading", error: null }));
    if (source === "demo") {
      const demo = createDemoStore(today);
      setState({ status: "ready", logs: demo.auditLogs, orgs: demo.organizations, error: null });
      return;
    }
    try {
      const [logs, orgs] = await Promise.all([
        apiSelect("v_audit_log", { order: "id", ascending: false, limit: 300 }),
        apiSelect("v_organizations", { order: "org_key", ascending: true }),
      ]);
      setState({ status: "ready", logs, orgs, error: null });
    } catch (err) {
      setState({ status: "error", logs: [], orgs: [], error: explainApiError(err, "Activity Logs") });
    }
  }, [source, today]);

  useEffect(() => {
    loadLogs();
  }, [loadLogs]);

  const orgByKey = useMemo(
    () => Object.fromEntries((state.orgs || []).map((o) => [o.org_key, o.org_code])),
    [state.orgs]
  );

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return state.logs.filter((l) => {
      if (resultFilter !== "ALL" && l.result !== resultFilter) return false;
      if (actorFilter !== "ALL" && l.actor_type !== actorFilter) return false;
      if (!q) return true;
      return (
        String(l.action || "").toLowerCase().includes(q) ||
        String(l.entity || "").toLowerCase().includes(q) ||
        String(l.entity_id || "").toLowerCase().includes(q) ||
        String(orgByKey[l.org_key] || "").toLowerCase().includes(q)
      );
    });
  }, [state.logs, search, resultFilter, actorFilter, orgByKey]);

  function exportCsv() {
    const header = ["ID", "Occurred At", "Actor Type", "Actor ID", "Org", "Action", "Entity", "Entity ID", "Result", "Details"];
    const rows = filtered.map((l) => [
      l.id,
      l.occurred_at,
      l.actor_type,
      l.actor_id || "",
      l.org_key != null ? orgByKey[l.org_key] || String(l.org_key) : "",
      l.action,
      l.entity || "",
      l.entity_id || "",
      l.result,
      l.details ? JSON.stringify(l.details) : "",
    ]);
    const prefix = source === "demo" ? "DEMO-" : "";
    downloadCsv(`${prefix}omnispace-audit-log-${today}.csv`, toCsv(header, rows));
    if (source !== "demo") {
      logExportEvent({ screen: "activity_logs", rowCount: rows.length, details: { search, result: resultFilter, actor: actorFilter } })
        .then((logged) => setAuditWarn(!logged));
    }
  }

  return (
    <>
      <PageHeader
        title="Activity Logs"
        subtitle="Append-only audit trail (Super Admin only; updates and deletes blocked at database level)"
      />

      <DataSourceBar source={source} setSource={setSource} note="Latest 300 events · Immutable ledger" />
      {source === "demo" ? <DemoBanner /> : null}
      {auditWarn ? <p className="form-error" role="status">{EXPORT_NOT_AUDITED}</p> : null}

      <div className="olap-toolbar">
        <input
          type="search"
          placeholder="Search action, entity, or org…"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          aria-label="Search audit events"
        />
        <label className="olap-inline small">
          Actor
          <select value={actorFilter} onChange={(e) => setActorFilter(e.target.value)}>
            <option value="ALL">All</option>
            <option value="user">Signed-in users</option>
            <option value="system">System</option>
            <option value="worker">Worker</option>
          </select>
        </label>
        <label className="olap-inline small">
          Result
          <select value={resultFilter} onChange={(e) => setResultFilter(e.target.value)}>
            <option value="ALL">All</option>
            <option value="success">Success</option>
            <option value="warning">Warning</option>
            <option value="failed">Failed</option>
          </select>
        </label>
        <span className="olap-spacer" />
        <button type="button" className="ghost olap-small-btn" onClick={loadLogs}>
          <RefreshCw size={14} aria-hidden="true" /> Refresh
        </button>
        <button type="button" className="olap-small-btn" onClick={exportCsv} disabled={!filtered.length}>
          <Download size={14} aria-hidden="true" /> Export CSV
        </button>
      </div>

      {state.status === "loading" ? <p className="muted">Loading audit events…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load audit log."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" ? (
        <section className="card">
          <div className="section-head">
            <h2>Audit Events ({filtered.length})</h2>
          </div>
          {filtered.length ? (
            <div className="scroll">
              <table>
                <thead>
                  <tr>
                    <th>ID</th>
                    <th>Occurred At (Manila)</th>
                    <th>Actor</th>
                    <th>Org</th>
                    <th>Action</th>
                    <th>Entity</th>
                    <th>Result</th>
                    <th>Details</th>
                  </tr>
                </thead>
                <tbody>
                  {filtered.map((l) => (
                    <tr key={l.id}>
                      <td>#{l.id}</td>
                      <td>{dateTimeLabel(l.occurred_at)}</td>
                      <td>{l.actor_type || "–"}</td>
                      <td>{l.org_key != null ? orgByKey[l.org_key] || `#${l.org_key}` : "–"}</td>
                      <td><code>{l.action}</code></td>
                      <td>
                        {l.entity || "–"}
                        {l.entity_id ? <span className="muted small"> ({l.entity_id})</span> : null}
                      </td>
                      <td><StatusBadge value={l.result} /></td>
                      <td>
                        <button
                          type="button"
                          className="olap-link"
                          onClick={() => setExpandedId(expandedId === l.id ? null : l.id)}
                        >
                          {expandedId === l.id ? "Hide" : "View"}
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : (
            <p className="muted small">No audit events match your filter.</p>
          )}
          {expandedId != null ? (
            <div style={{ marginTop: 12 }}>
              <p className="small muted">
                <strong>Event #{expandedId} details:</strong>
              </p>
              <pre className="json-box">
                {JSON.stringify(
                  filtered.find((l) => l.id === expandedId)?.details || {},
                  null,
                  2
                )}
              </pre>
            </div>
          ) : null}
        </section>
      ) : null}
    </>
  );
}
