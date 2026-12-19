"use client";

// Executive Dashboard: how the business did, and whether the numbers can be trusted. Laid out like the owner's
// portal design (KPI cards, a trend panel with a side column, then a store scorecard). Numbers and health rules come
// from lib/executive.js; this file only loads rows and draws them.

import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import { ChartLine, CircleAlert, CircleCheck, CircleDashed, Database, FileText, LayoutGrid, Percent, TrendingUp } from "lucide-react";
import { DataSourceBar, DemoBanner, MissingSourceNotice } from "./DataSourceBar";
import { apiCount, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { EXEC_RANGES, agoLabel, buildExecutiveView, execBounds, shortDay } from "../lib/executive.js";
import { StoreMultiples } from "./ExecCharts";
import { Badge, CardHead, Donut, Kpi, PageTitle, PeriodPicker, PeriodStrip, seriesClass } from "./ui";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";
import { countFmt, dateTimeLabel, dayLabel, displayMoney, pctValue } from "../lib/format";

// A read that the signed-in role may not be allowed to make: null means "not visible", never zero.
async function optional(promise) {
  try {
    return await promise;
  } catch {
    return null;
  }
}

function greeting(name) {
  const h = Number(new Date().toLocaleString("en-US", { hour: "numeric", hour12: false, timeZone: "Asia/Manila" }));
  const part = h < 12 ? "morning" : h < 18 ? "afternoon" : "evening";
  const first = String(name || "").split(/[\s@]/)[0];
  return `Good ${part}${first ? `, ${first}` : ""}. Here's how the business did, up to yesterday.`;
}

const signed = (v) => `${v >= 0 ? "+" : ""}${(v * 100).toFixed(1)}%`;
const STATE_ICON = { healthy: CircleCheck, attention: CircleAlert, not_live: CircleDashed };
const STATE_CLASS = { healthy: "health-ok", attention: "health-warn", not_live: "health-off" };
const STATE_TONE = { healthy: "success", attention: "warning", not_live: "neutral" };
const FRESH_TONE = { fresh: "success", aging: "warning", stale: "danger", unknown: "neutral" };

async function loadLive(bounds, isAdmin) {
  const [organizations, connections, checkpoints, dailyKpis] = await Promise.all([
    apiSelect("v_organizations", { order: "org_key", ascending: true }),
    apiSelect("v_org_connections", { order: "org_key", ascending: true }),
    apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
    apiSelect("v_daily_kpis", {
      order: "full_date",
      ascending: true,
      limit: 5000,
      filters: [
        { op: "gte", col: "full_date", val: bounds.prevFrom },
        { op: "lte", col: "full_date", val: bounds.to },
      ],
    }),
  ]);
  const codes = organizations.map((o) => o.org_code);
  const [batches, reconciliation, newest, held] = await Promise.all([
    optional(apiSelect("v_sync_batches", { order: "queued_at", ascending: false, limit: 300 })),
    optional(
      apiSelect("v_reconciliation", {
        order: "control_date",
        ascending: true,
        limit: 2000,
        filters: [{ op: "eq", col: "status", val: "mismatch" }],
      }),
    ),
    // Each store's newest and oldest day WITH SALES (a returns-only or empty day does not count): the newest says
    // where its data stops, both decide whether it can be compared with the previous period.
    Promise.all(
      codes.flatMap((code) =>
        [false, true].map((ascending) =>
          optional(
            apiSelect("v_daily_kpis", {
              order: "full_date",
              ascending,
              limit: 1,
              filters: [
                { op: "eq", col: "org_code", val: code },
                { op: "gt", col: "orders", val: 0 },
              ],
            }),
          ),
        ),
      ),
    ),
    // Held records are an admin screen; executives see "visible to admins" instead of a number.
    isAdmin
      ? Promise.all(
          codes.map((code) =>
            optional(
              apiCount("v_quarantine", [
                { op: "eq", col: "status", val: "open" },
                { op: "eq", col: "org_code", val: code },
              ]),
            ),
          ),
        )
      : null,
  ]);
  const lastDataDay = {};
  const firstDataDay = {};
  codes.forEach((code, i) => {
    const last = newest[2 * i]?.[0];
    const first = newest[2 * i + 1]?.[0];
    if (last) lastDataDay[code] = last.full_date;
    if (first) firstDataDay[code] = first.full_date;
  });
  let heldByOrg = null;
  if (held && held.every((n) => n != null)) {
    heldByOrg = Object.fromEntries(codes.map((code, i) => [code, held[i]]));
  }
  return { organizations, connections, checkpoints, dailyKpis, batches, reconciliation, lastDataDay, firstDataDay, heldByOrg };
}

function loadDemo(today, isAdmin) {
  const demo = createDemoStore(today);
  const heldByOrg = {};
  for (const q of demo.quarantine || []) if (q.status === "open") heldByOrg[q.org_code] = (heldByOrg[q.org_code] || 0) + 1;
  return {
    organizations: demo.organizations,
    connections: demo.connections,
    checkpoints: demo.checkpoints,
    dailyKpis: demo.dailyKpis,
    batches: demo.batches,
    reconciliation: isAdmin ? demo.reconciliation : null,
    heldByOrg: isAdmin ? heldByOrg : null,
  };
}

export default function ExecutiveScreen() {
  const { role, displayName } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [rangeKey, setRangeKey] = useState("30d");
  const [sort, setSort] = useState("sales");
  const [state, setState] = useState({ status: "loading", data: null, error: null, at: null });
  const bounds = useMemo(() => execBounds(rangeKey, today), [rangeKey, today]);

  useEffect(() => {
    let cancelled = false;
    async function load() {
      setState((s) => ({ ...s, status: "loading", error: null }));
      try {
        const data = source === "demo" ? loadDemo(today, isAdmin) : await loadLive(bounds, isAdmin);
        if (!cancelled) setState({ status: "ready", data, error: null, at: new Date() });
      } catch (err) {
        if (!cancelled) setState({ status: "error", data: null, error: explainApiError(err, "The Executive Dashboard"), at: null });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds, isAdmin]);

  const now = state.at || new Date();
  const view = useMemo(
    () => (state.data ? buildExecutiveView(state.data, { bounds, today, now: state.at || new Date() }) : null),
    [state.data, state.at, bounds, today],
  );

  const orgNames = useMemo(() => {
    const out = {};
    for (const o of (state.data?.organizations || []).slice().sort((x, y) => (x.org_key ?? 0) - (y.org_key ?? 0))) {
      out[o.org_code] = o.org_name || o.org_code;
    }
    return out;
  }, [state.data]);
  const colour = (code) => seriesClass(Math.max(0, Object.keys(orgNames).indexOf(code)));

  const k = view?.kpis.current;
  const ch = view?.kpis.change;
  const days = bounds.days;
  const live = view ? view.health.filter((s) => s.sales) : [];
  const total = live.reduce((a, s) => a + (s.sales?.net_sales_php || 0), 0);
  const scorecard = [...(view?.health || [])].sort((a, b) =>
    sort === "name"
      ? String(a.org_name).localeCompare(String(b.org_name))
      : (b.sales?.net_sales_php || 0) - (a.sales?.net_sales_php || 0),
  );
  const why = view?.kpis.why || {};
  const whyText = (code) => {
    const w = why[code];
    if (!w) return null;
    if (w.reason === "behind") return `data stops on ${shortDay(w.day)}`;
    if (w.reason === "new") return `data starts on ${shortDay(w.day)}`;
    if (w.reason === "no_previous") return "no sales in the previous period";
    return "no sales in this period";
  };
  const changeOf = (code) => {
    if (!view || !view.kpis.compared.includes(code)) return null;
    const rows = (state.data?.dailyKpis || []).filter((r) => r.org_code === code);
    const sum = (from, to) => rows.filter((r) => r.full_date >= from && r.full_date <= to).reduce((a, r) => a + Number(r.net_sales_php || 0), 0);
    const cur = sum(bounds.from, bounds.to);
    const prev = sum(bounds.prevFrom, bounds.prevTo);
    return prev > 0 ? (cur - prev) / prev : null;
  };
  const noCost = !k || k.gross_profit_php == null || !k.cost_coverage_pct;
  const comparedNote =
    view && view.kpis.compared.length
      ? `vs the previous ${days} days${view.kpis.notCompared.length ? `, ${view.kpis.compared.map((c) => orgNames[c] || c).join(" and ")} only` : ""}`
      : "No store can be compared with the previous period";

  return (
    <>
      <PageTitle
        title="Executive Dashboard"
        subtitle={greeting(displayName)}
        actions={
          <>
            <Link className="btn btn-secondary" href="/olap-explorer?tab=reports">
              <FileText size={16} aria-hidden="true" /> Report Center
            </Link>
            <Link className="btn btn-primary" href="/olap-explorer">
              <LayoutGrid size={16} aria-hidden="true" /> Explore OLAP
            </Link>
          </>
        }
      />

      <PeriodStrip
        title={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)}`}
        note={`Asia/Manila · complete days, today excluded${state.at ? ` · as of ${dateTimeLabel(state.at.toISOString())}` : ""}`}
        status={
          <>
            {view ? (
              <Badge tone={FRESH_TONE[view.freshness.state]} title="Syncs run about every 2 hours">
                Warehouse {view.freshness.label.toLowerCase()}
                {view.freshness.at ? ` · synced ${agoLabel(view.freshness.at, now)}` : ""}
              </Badge>
            ) : null}
            <DataSourceBar source={source} setSource={setSource} note="" />
          </>
        }
      >
        <PeriodPicker ranges={EXEC_RANGES} value={rangeKey} onChange={setRangeKey} />
      </PeriodStrip>
      {source === "demo" ? <DemoBanner /> : null}

      {state.status === "error" ? (
        <MissingSourceNotice message={state.error?.text} onUseDemo={DEMO_ENABLED ? () => setSource("demo") : undefined} />
      ) : null}

      {view ? (
        <>
          <div className="kpi-grid">
            <Kpi
              label="Net sales"
              value={displayMoney(k.net_sales_php)}
              note="Completed sales after discounts"
              hint="Before tax and shipping. Refunds are shown separately, not taken off."
              icon={ChartLine}
              action={{ href: "/bi-analytics", label: "Explore sales" }}
            />
            <Kpi
              label="Sales growth"
              value={ch.net_sales_php == null ? "N/A" : signed(ch.net_sales_php)}
              note={comparedNote}
              noteTone={ch.net_sales_php == null ? undefined : ch.net_sales_php >= 0 ? "up" : "down"}
              hint="Only stores whose data covers both periods in full are compared."
              icon={TrendingUp}
              action={{ href: "/bi-analytics", label: "Explore sales" }}
            />
            <Kpi
              label="Completed orders"
              value={countFmt(k.orders)}
              note={ch.orders == null ? "Orders in the period" : `${signed(ch.orders)} ${comparedNote}`}
              icon={FileText}
              action={{ href: "/olap-explorer", label: "Explore orders" }}
            />
            <Kpi
              label="Average order value"
              value={k.avg_order_value_php == null ? "N/A" : displayMoney(k.avg_order_value_php)}
              note="Net sales per completed order"
              icon={Database}
              tone="purple"
              action={{ href: "/bi-analytics", label: "Explore sales" }}
            />
            <Kpi
              label="Gross profit"
              value={noCost ? "N/A" : displayMoney(k.gross_profit_php)}
              note={noCost ? "No store sends product costs yet" : `For the ${pctValue(k.cost_coverage_pct, 0)} of sales that have a cost`}
              hint="Net sales minus the recorded cost of what was sold, for sales that have a cost."
              icon={ChartLine}
              tone="teal"
              action={{ href: "/bi-analytics", label: "Explore finance" }}
            />
            <Kpi
              label="Gross margin"
              value={k.gross_margin_pct == null ? "N/A" : pctValue(k.gross_margin_pct)}
              note="Gross profit ÷ net sales that have a cost"
              hint="Worked out from totals, never by averaging the stores' margins."
              icon={Percent}
              tone="purple"
              action={{ href: "/bi-analytics", label: "Explore finance" }}
            />
          </div>
          {view.kpis.notCompared.length ? (
            <p className="fine-print">
              Net sales include every store. Growth leaves out{" "}
              {view.kpis.notCompared.map((c) => `${orgNames[c] || c} (${whyText(c)})`).join(" and ")}, so a gap in
              the data never reads as a fall or a rise.
            </p>
          ) : null}

          <div className="dashboard-grid">
            <section className="card trend-panel">
              <CardHead title="Net sales by store" subtitle={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)} · PHP · each store on its own scale`} />
              <StoreMultiples byOrg={view.byOrg} names={orgNames} />
            </section>
            <div className="dashboard-side">
              <section className="card">
                <CardHead title="Sales contribution" subtitle="Share of net sales and gross margin by store" />
                {total > 0 ? (
                  <Donut
                    label={`Net sales ${displayMoney(total)} by store`}
                    center={displayMoney(total)}
                    parts={live.map((s) => ({ key: s.org_code, value: s.sales.net_sales_php, tone: colour(s.org_code) }))}
                  />
                ) : null}
                <ul className="contribution">
                  {[...live]
                    .sort((a, b) => b.sales.net_sales_php - a.sales.net_sales_php)
                    .map((s) => (
                      <li key={s.org_code} className={colour(s.org_code)}>
                        <Link className="contribution-name" href={`/organizations?org=${encodeURIComponent(s.org_code)}`}>
                          <i aria-hidden="true" />
                          {s.org_name}
                        </Link>
                        <p>
                          {displayMoney(s.sales.net_sales_php)} · {s.sales.share == null ? "–" : `${(s.sales.share * 100).toFixed(1)}%`}
                        </p>
                        <p className="muted">Gross margin: {s.sales.gross_margin_pct == null ? "N/A (no costs)" : pctValue(s.sales.gross_margin_pct)}</p>
                      </li>
                    ))}
                </ul>
                {!live.length ? <p className="muted small">No store has sales in this period.</p> : null}
              </section>
              <section className="card">
                <CardHead title="Data health" subtitle={view.headline.text} />
                <ul className="health-list">
                  {view.health.map((s) => {
                    const Icon = STATE_ICON[s.state];
                    return (
                      <li key={s.org_code}>
                        <Icon size={18} className={STATE_CLASS[s.state]} aria-hidden="true" />
                        <strong>
                          {s.org_name} · {s.label}
                        </strong>
                        <p>
                          {s.state === "healthy"
                            ? `Synced ${agoLabel(s.lastSuccessAt, now)}; daily totals match the store.`
                            : s.reasons.join(" ")}
                        </p>
                      </li>
                    );
                  })}
                </ul>
              </section>
            </div>
          </div>

          <section className="card">
            <CardHead
              title="Store scorecard"
              subtitle="Sales for the period, change against the previous period, and how complete each store's data is."
              action={
                <label className="field scorecard-sort">
                  <span>Sort by</span>
                  <select value={sort} onChange={(e) => setSort(e.target.value)}>
                    <option value="sales">Net sales</option>
                    <option value="name">Store</option>
                  </select>
                </label>
              }
            />
            <div className="table-wrap" role="region" aria-label="Store scorecard" tabIndex={0}>
              <table>
                <thead>
                  <tr>
                    <th scope="col">Store</th>
                    <th scope="col" className="r">Net sales</th>
                    <th scope="col" className="r">Share</th>
                    <th scope="col" className="r">Growth</th>
                    <th scope="col" className="r">Gross margin</th>
                    <th scope="col" className="r">Sales with a cost</th>
                    <th scope="col">Data through</th>
                    <th scope="col">Status</th>
                  </tr>
                </thead>
                <tbody>
                  {scorecard.map((s) => {
                    const g = changeOf(s.org_code);
                    return (
                      <tr key={s.org_code}>
                        <th scope="row">
                          <Link className="table-link" href={`/organizations?org=${encodeURIComponent(s.org_code)}`}>
                            {s.org_name}
                          </Link>
                          <small>{s.org_code}</small>
                        </th>
                        <td className="r">{s.sales ? displayMoney(s.sales.net_sales_php) : "–"}</td>
                        <td className="r">{s.sales?.share == null ? "–" : `${(s.sales.share * 100).toFixed(1)}%`}</td>
                        <td className="r" title={whyText(s.org_code) || undefined}>
                          {g == null ? <span className="muted">{whyText(s.org_code) ? "Not compared" : "–"}</span> : signed(g)}
                        </td>
                        <td className="r">{s.sales?.gross_margin_pct == null ? "N/A" : pctValue(s.sales.gross_margin_pct)}</td>
                        <td className="r">{s.sales ? pctValue(costShare(state.data.dailyKpis, s.org_code, bounds), 0) : "–"}</td>
                        <td>{s.lastDataDay ? shortDay(s.lastDataDay) : "No data yet"}</td>
                        <td>
                          <Badge tone={STATE_TONE[s.state]}>{s.label}</Badge>
                        </td>
                      </tr>
                    );
                  })}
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

// Share of a store's net sales in the period that has a recorded cost (A1 cost coverage), in percent.
function costShare(rows, code, bounds) {
  let net = 0;
  let costed = 0;
  for (const r of rows || []) {
    if (r.org_code !== code || r.full_date < bounds.from || r.full_date > bounds.to) continue;
    net += Number(r.net_sales_php || 0);
    costed += Number(r.net_sales_costed_php || 0);
  }
  return net > 0 ? (costed * 100) / net : null;
}
