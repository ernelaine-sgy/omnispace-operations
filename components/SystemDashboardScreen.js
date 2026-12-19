"use client";

// Super Admin System Dashboard (specification module 06): is every store's data arriving, on time and clean?
// Reads sync and quality metadata only, never sales. Numbers and states come from lib/adminOverview.js.

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { ArrowRight, Building2, CircleAlert, Clock, Database, ShieldCheck, Timer, TriangleAlert } from "lucide-react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner, MissingSourceNotice, StatusBadge } from "./DataSourceBar";
import { RunOutcomesChart } from "./ExecCharts";
import { addDays, apiCount, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { agoLabel } from "../lib/executive.js";
import { buildAdminOverview } from "../lib/adminOverview.js";
import { DEMO_ENABLED } from "../lib/config";
import { countFmt, dateTimeLabel, pctValue } from "../lib/format";

async function optional(promise) {
  try {
    return await promise;
  } catch {
    return null;
  }
}

const STATE_PILL = {
  healthy: { value: "succeeded", label: "Healthy" },
  stale: { value: "partial", label: "Stale" },
  failed: { value: "failed", label: "Failed" },
  paused: { value: "paused", label: "Paused" },
  attention: { value: "partial", label: "Needs attention" },
  unknown: { value: "", label: "Unknown" },
  not_live: { value: "", label: "Not live yet" },
};
const SEVERITY_PILL = { high: "failed", medium: "partial", low: "" };

function Tile({ label, value, note, hint, icon: Icon, iconTone = "" }) {
  return (
    <div className="kpi" title={hint}>
      <div className="kpi-label">
        <span>{label}</span>
        {Icon ? (
          <span className={`kpi-icon ${iconTone}`} aria-hidden="true">
            <Icon size={18} strokeWidth={1.8} />
          </span>
        ) : null}
      </div>
      <div className="kpi-value">{value}</div>
      {note ? <div className="kpi-note">{note}</div> : null}
    </div>
  );
}

async function loadLive(today) {
  const [organizations, connections, checkpoints] = await Promise.all([
    apiSelect("v_organizations", { order: "org_key", ascending: true }),
    apiSelect("v_org_connections", { order: "org_key", ascending: true }),
    apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
  ]);
  const codes = organizations.map((o) => o.org_code);
  const [sourceSystems, batches, reconciliation, held] = await Promise.all([
    optional(apiSelect("v_source_systems", { order: "org_key", ascending: true })),
    optional(
      apiSelect("v_sync_batches", {
        order: "queued_at",
        ascending: false,
        limit: 2000,
        filters: [{ op: "gte", col: "queued_at", val: `${addDays(today, -15)}T00:00:00+08:00` }],
      }),
    ),
    optional(apiSelect("v_reconciliation", { order: "control_date", ascending: true, limit: 2000, filters: [{ op: "eq", col: "status", val: "mismatch" }] })),
    Promise.all(
      codes.map((code) =>
        optional(apiCount("v_quarantine", [{ op: "eq", col: "status", val: "open" }, { op: "eq", col: "org_code", val: code }])),
      ),
    ),
  ]);
  const heldByOrg = held.every((n) => n != null) ? Object.fromEntries(codes.map((c, i) => [c, held[i]])) : null;
  return { organizations, connections, checkpoints, sourceSystems, batches: batches || [], reconciliation, heldByOrg };
}

function loadDemo(today) {
  const demo = createDemoStore(today);
  const heldByOrg = {};
  for (const q of demo.quarantine || []) if (q.status === "open") heldByOrg[q.org_code] = (heldByOrg[q.org_code] || 0) + 1;
  return {
    organizations: demo.organizations,
    connections: demo.connections,
    checkpoints: demo.checkpoints,
    sourceSystems: demo.sourceSystems,
    batches: demo.batches,
    reconciliation: demo.reconciliation,
    heldByOrg,
  };
}

export default function SystemDashboardScreen() {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [state, setState] = useState({ status: "loading", data: null, error: null, at: null });

  // Re-read when a store pushes a change (lib/live.js); such a re-read keeps the page as it is until new data arrives.
  const liveTick = useLiveTick({ enabled: source !== "demo" });
  const lastLiveTick = useRef(liveTick);
  useEffect(() => {
    const quiet = lastLiveTick.current !== liveTick;
    lastLiveTick.current = liveTick;
    let cancelled = false;
    (async () => {
      if (!quiet) setState((s) => ({ ...s, status: "loading", error: null }));
      try {
        const data = source === "demo" ? loadDemo(today) : await loadLive(today);
        if (!cancelled) setState({ status: "ready", data, error: null, at: new Date() });
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "The System Dashboard"), at: null });
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [source, today, liveTick]);

  const now = state.at || new Date();
  const view = useMemo(() => (state.data ? buildAdminOverview(state.data, { today, now: state.at || new Date() }) : null), [state.data, state.at, today]);
  const k = view?.kpis;

  return (
    <div className="exec">
      <div className="page-title">
        <PageHeader title="System Dashboard" subtitle="Whether every store's data is arriving on time and clean. This page reads sync records only, never sales." />
        <div className="page-actions">
          <Link className="btn btn-primary" href="/data-integration">
            <Database size={16} aria-hidden="true" /> Data Integration
          </Link>
        </div>
      </div>
      {source === "demo" ? <DemoBanner /> : null}
      <div className="period-strip">
        <div className="period-context">
          <span className="period-icon" aria-hidden="true">
            <Clock size={18} />
          </span>
          <div>
            <strong>Sync health</strong>
            <p className="small">
              Last 7 days of runs · stale after 6 hours
              {state.at ? ` · as of ${dateTimeLabel(state.at.toISOString())}` : ""}
            </p>
          </div>
        </div>
        <div className="period-controls">
          <DataSourceBar source={source} setSource={setSource} note="" />
        </div>
      </div>

      {state.status === "error" ? (
        <MissingSourceNotice message={state.error?.text} onUseDemo={DEMO_ENABLED ? () => setSource("demo") : undefined} />
      ) : null}

      {view ? (
        <>
          <section className={`card exec-headline ${view.headline.tone}`} aria-live="polite">
            <p className="exec-headline-text">{view.headline.text}</p>
            <p className="muted small">
              {k.lastSuccessAt ? `Newest successful sync ${agoLabel(k.lastSuccessAt, now)}` : "No successful sync yet"} · stale after 6 hours
            </p>
          </section>

          <div className="exec-kpis">
            <Tile label="Connected companies" value={`${k.connected.value} / ${k.connected.of}`} note="Enabled and synced at least once" icon={Building2} />
            <Tile label="Active sources" value={k.activeSources == null ? "N/A" : countFmt(k.activeSources)} note="Store databases registered" icon={Database} iconTone="purple" />
            <Tile
              label="Run success, 7 days"
              value={k.runSuccess == null ? "N/A" : pctValue(k.runSuccess * 100, 1)}
              note={`${k.runs.succeeded} of ${k.runs.succeeded + k.runs.partial + k.runs.failed} completed runs`}
              hint="Successful runs ÷ completed runs. Running and cancelled runs are left out."
              icon={ShieldCheck}
              iconTone="teal"
            />
            <Tile label="Rejected records, 7 days" value={countFmt(k.rejected)} note="Held back for review" icon={CircleAlert} iconTone="amber" />
            <Tile label="Freshness breaches" value={countFmt(k.breaches)} note="Stores with no good sync in 6 h" icon={Timer} iconTone="amber" />
            <Tile label="Data quality score" value="N/A" note="Rule results aren't recorded yet" hint="Needs per-rule pass counts (specification module 10)." icon={TriangleAlert} iconTone="purple" />
          </div>

          <section className="card">
            <div className="section-head">
              <h2>Stores and datasets</h2>
              <Link className="btn-link" href="/data-integration">
                Open Data Integration <ArrowRight size={14} aria-hidden="true" />
              </Link>
            </div>
            <div className="scroll">
              <table className="sys-table">
                <thead>
                  <tr>
                    <th>Store</th>
                    <th>State</th>
                    <th>Datasets (last good sync)</th>
                    <th>Held</th>
                    <th>Days not matching</th>
                  </tr>
                </thead>
                <tbody>
                  {view.stores.map((s) => (
                    <tr key={s.org_code}>
                      <td>
                        <strong>{s.org_code}</strong>
                        <div className="muted small">{s.org_name}</div>
                      </td>
                      <td>
                        <StatusBadge value={STATE_PILL[s.state]?.value} label={STATE_PILL[s.state]?.label || s.state} />
                      </td>
                      <td>
                        {s.datasets.length ? (
                          <div className="sys-datasets small">
                            {s.datasets.map((d) => (
                              <span key={d.entity}>
                                {d.entity.replace(/_/g, " ")}: {d.ageLabel}
                                {d.state !== "healthy" ? <span className="muted"> ({STATE_PILL[d.state]?.label.toLowerCase()})</span> : null}
                              </span>
                            ))}
                          </div>
                        ) : (
                          <span className="muted small">{s.reasons[0] || "No datasets yet"}</span>
                        )}
                      </td>
                      <td>{s.openHeld == null ? "N/A" : countFmt(s.openHeld)}</td>
                      <td>{s.mismatches == null ? "N/A" : countFmt(s.mismatches.count)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <div className="two exec-two">
            <section className="card">
              <div className="section-head">
                <h2>Sync runs, last 14 days</h2>
              </div>
              <RunOutcomesChart daily={view.daily} />
            </section>
            <section className="card">
              <div className="section-head">
                <h2>Open issues</h2>
                <span className="muted small">{view.incidents.length ? "Worst first" : ""}</span>
              </div>
              {view.incidents.length ? (
                <ul className="sys-incidents small">
                  {view.incidents.slice(0, 8).map((i) => (
                    <li key={i.text}>
                      <StatusBadge value={SEVERITY_PILL[i.severity]} label={i.severity} />
                      <span>{i.text}</span>
                    </li>
                  ))}
                </ul>
              ) : (
                <p className="small">Nothing open. Every connected store synced recently with no held records or mismatched days.</p>
              )}
              {view.incidents.length > 8 ? <p className="muted small">{view.incidents.length - 8} more on Data Integration.</p> : null}
            </section>
          </div>
        </>
      ) : state.status === "loading" ? (
        <p className="muted">Loading…</p>
      ) : null}
    </div>
  );
}
