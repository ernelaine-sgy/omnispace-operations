"use client";

// Super Admin System Dashboard overview (specification module 06): is every store's data arriving, on time and clean?
// Reads sync and quality metadata only, never sales. Numbers and states come from lib/adminOverview.js.
// Since 22 Dec 2026 it is the Overview tab of the combined System Dashboard (components/DataIntegrationScreen.js),
// which passes the shared live/demo `source` and `onOpenTab` to jump to the detail tabs.

import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { Building2, CircleAlert, ShieldCheck, Timer } from "lucide-react";
import { DataSourceBar, DemoBanner, MissingSourceNotice } from "./DataSourceBar";
import { Badge, CardHead, Kpi, PeriodStrip } from "./ui";
import { RunOutcomesChart } from "./ExecCharts";
import TopCustomersCard from "./TopCustomersCard";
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

const STATE_LABEL = {
  healthy: "Healthy",
  stale: "Stale",
  failed: "Failed",
  paused: "Paused",
  attention: "Needs attention",
  unknown: "Unknown",
  not_live: "Not live yet",
};
const STATE_TONE = { healthy: "success", stale: "warning", failed: "danger", paused: "neutral", attention: "warning", unknown: "neutral", not_live: "neutral" };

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

export default function SystemDashboardScreen({ source: sharedSource, setSource: setSharedSource, onOpenTab }) {
  const today = useMemo(() => manilaToday(), []);
  const [ownSource, setOwnSource] = useState("warehouse");
  const source = sharedSource ?? ownSource;
  const setSource = setSharedSource ?? setOwnSource;
  const openTab = (key) => (onOpenTab ? onOpenTab(key) : undefined);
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
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "The System Dashboard overview"), at: null });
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
    <>
      <PeriodStrip
        title="Sync health"
        note={`Runs of the last 7 days · an organization is stale after 6 hours without a good sync${state.at ? ` · as of ${dateTimeLabel(state.at.toISOString())}` : ""}`}
        status={
          <>
            {view ? (
              <Badge tone={k.breaches === 0 && k.lastSuccessAt ? "success" : "warning"}>
                {k.lastSuccessAt
                  ? `${k.breaches === 0 ? "Healthy · " : ""}Newest good sync ${agoLabel(k.lastSuccessAt, now)}`
                  : "No successful sync yet"}
              </Badge>
            ) : null}
            {sharedSource ? null : <DataSourceBar source={source} setSource={setSource} note="" />}
          </>
        }
      />
      {source === "demo" && !sharedSource ? <DemoBanner /> : null}

      {state.status === "error" ? (
        <MissingSourceNotice message={state.error?.text} onUseDemo={DEMO_ENABLED ? () => setSource("demo") : undefined} />
      ) : null}

      {view ? (
        <>
          <div className="kpi-grid four">
            <Kpi label="Connected organizations" value={`${k.connected.value} of ${k.connected.of}`} note="Switched on and synced at least once" icon={Building2} />
            <Kpi
              label="Run success, 7 days"
              value={k.runSuccess == null ? "N/A" : pctValue(k.runSuccess * 100, 1)}
              note={`${k.runs.succeeded} of ${k.runs.succeeded + k.runs.partial + k.runs.failed} finished runs succeeded`}
              hint="Successful runs ÷ finished runs. Running and cancelled runs are left out."
              icon={ShieldCheck}
              tone="teal"
            />
            <Kpi label="Records held back, 7 days" value={countFmt(k.rejected)} note="Rejected by checks and waiting for review" icon={CircleAlert} tone="amber" />
            <Kpi
              label="Stale organizations"
              value={countFmt(k.breaches)}
              note={k.breaches === 0 ? "Healthy · all live orgs synced within 6 hours" : "No good sync in the last 6 hours"}
              icon={Timer}
              tone={k.breaches === 0 ? "teal" : "amber"}
            />
          </div>

          <div className="dashboard-grid">
            <section className="card trend-panel">
              <CardHead title="Sync runs, last 14 days" subtitle="Finished runs per day, by outcome" />
              <RunOutcomesChart daily={view.daily} />
            </section>
            <div className="dashboard-side">
              <section className="card">
                <CardHead title="Open issues" subtitle={view.incidents.length ? `${view.incidents.length} open, worst first` : view.headline.text} />
                {view.incidents.length ? (
                  <ul className="health-list">
                    {view.incidents.slice(0, 8).map((i) => (
                      <li key={i.text}>
                        <CircleAlert size={18} className={i.severity === "high" ? "error" : "health-warn"} aria-hidden="true" />
                        <strong>{i.severity === "high" ? "High" : i.severity === "medium" ? "Medium" : "Low"}</strong>
                        <p>{i.text}</p>
                      </li>
                    ))}
                  </ul>
                ) : (
                  <p className="small">Nothing open. Every connected organization synced recently with no held records or mismatched days.</p>
                )}
                {view.incidents.length > 8 ? <p className="muted small mt-3">{view.incidents.length - 8} more on the Connections &amp; Sync and Batches &amp; Logs tabs.</p> : null}
              </section>
            </div>
          </div>

          {/* Top customers (user request, 22 Dec 2026): pseudonyms only; the full view is BI Analytics, Customers tab. */}
          <TopCustomersCard source={source} />

          <section className="card">
            <CardHead
              title="Organizations and datasets"
              subtitle="Each organization's datasets with the time of their last good sync"
              action={
                onOpenTab ? (
                  <button type="button" className="btn btn-ghost" onClick={() => openTab("connections")}>
                    Open Connections &amp; Sync
                  </button>
                ) : null
              }
            />
            <div className="table-wrap" role="region" aria-label="Organizations and datasets" tabIndex={0}>
              <table>
                <thead>
                  <tr>
                    <th scope="col">Organization</th>
                    <th scope="col">Status</th>
                    <th scope="col">Datasets (last good sync)</th>
                    <th scope="col" className="r">Held for review</th>
                    <th scope="col" className="r">Days not matching</th>
                  </tr>
                </thead>
                <tbody>
                  {view.stores.map((s) => (
                    <tr key={s.org_code}>
                      <th scope="row">
                        {s.org_name}
                        <small>{s.org_code}</small>
                      </th>
                      <td>
                        <Badge tone={STATE_TONE[s.state] || "neutral"}>{STATE_LABEL[s.state] || s.state}</Badge>
                      </td>
                      <td>
                        {s.datasets.length ? (
                          <div className="sys-datasets small">
                            {s.datasets.map((d) => (
                              <span key={d.entity}>
                                {d.entity.replace(/_/g, " ")}: {d.ageLabel}
                                {d.state !== "healthy" ? <span className="muted"> ({(STATE_LABEL[d.state] || d.state).toLowerCase()})</span> : null}
                              </span>
                            ))}
                          </div>
                        ) : (
                          <span className="muted small">{s.reasons[0] || "No datasets yet"}</span>
                        )}
                      </td>
                      <td className="r">{s.openHeld == null ? "N/A" : countFmt(s.openHeld)}</td>
                      <td className="r">{s.mismatches == null ? "N/A" : countFmt(s.mismatches.count)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      ) : state.status === "loading" ? (
        <p className="muted">Loading…</p>
      ) : null}
    </>
  );
}
