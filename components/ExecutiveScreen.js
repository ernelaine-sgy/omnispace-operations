"use client";

// Executive Dashboard: how the business did, and whether the numbers can be trusted. Laid out like the owner's
// portal design (KPI cards, a trend panel with a side column, then a store scorecard). Numbers and health rules come
// from lib/executive.js; this file only loads rows and draws them.

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { Banknote, ChartLine, CircleAlert, FileText, LayoutGrid, Percent, ShoppingBag, TrendingUp } from "lucide-react";
import { DataSourceBar, DemoBanner, MissingSourceNotice } from "./DataSourceBar";
import { apiCount, apiRpc, apiSelect, apiSelectAll, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { agoLabel, attentionItems, buildExecutiveView, fmtKpi, monthToDate, shortDay, stockRisks } from "../lib/executive.js";
import { kpiDefinition } from "../lib/finance.js";
import KpiDetailDialog, { STATUS_BADGE, changeText } from "./KpiDetailDialog";
import { shownFrom } from "../lib/periods.js";
import { addDays, daysBetween } from "../lib/olap.js";
import { usePeriod } from "./usePeriod";
import { StoreMultiples } from "./ExecCharts";
import EChartBox from "./EChartBox";
import ProfitBridgePanel from "./ProfitBridgePanel";
import { recognizedRows } from "../lib/decision.js";
import { Badge, Breakdown, CardHead, Kpi, MtdBars, PageTitle, PeriodPicker, PeriodStrip, seriesClass } from "./ui";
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
const FRESH_TONE = { fresh: "success", aging: "warning", stale: "danger", unknown: "neutral" };
const KPI_ICON = {
  total_revenue: Banknote,
  net_sales: ChartLine,
  net_sales_growth_pct: TrendingUp,
  gross_margin_pct: Percent,
  completed_orders: ShoppingBag,
  avg_order_value: Banknote,
  inventory_turnover: LayoutGrid,
};
const KPI_TONE = { total_revenue: "teal", gross_margin_pct: "purple", completed_orders: "teal" };
const KPI_EMPTY = {
  gross_margin_pct: "No organization sends product costs for this period",
  inventory_turnover: "Needs stock snapshots with costs in the period",
  net_sales_growth_pct: "No organization can be compared with the previous period",
};
// The line under a KPI value: the change against the previous period, or why there is none.
function kpiNote(kp, chg) {
  if (kp.value == null) return KPI_EMPTY[kp.code] || "Not available";
  if (kp.code === "net_sales_growth_pct") return kp.previous == null ? "Against the previous period" : null;
  if (kp.code === "inventory_turnover") return kp.availability === "partial" ? "Partial: few stock snapshot days" : "Cost of goods sold ÷ average stock value";
  return chg ? `${chg} vs previous period${kp.availability === "partial" ? " · partial data" : ""}` : kp.availability === "partial" ? "Partial data: open Details" : "Not compared with the previous period";
}
function kpiTone(kp) {
  if (kp.code === "net_sales_growth_pct") return kp.value == null ? undefined : kp.value >= 0 ? "up" : "down";
  if (kp.change == null) return undefined;
  return kp.change >= 0 ? "up" : "down";
}

async function loadLive(bounds, isAdmin, today) {
  // Daily rows for the period, the previous period and this month (month-to-date targets), whichever is earliest,
  // up to yesterday: a period in an earlier year still needs this month's days for the target panel.
  const yesterday = addDays(today, -1);
  const monthStart = `${yesterday.slice(0, 7)}-01`;
  const from = [monthStart, bounds.from, ...(bounds.noPrevious ? [] : [bounds.prevFrom])].sort()[0];
  const until = bounds.to > yesterday ? bounds.to : yesterday;
  const [organizations, connections, checkpoints, dailyKpis, targets, inventory, policy, kpiTargets, kpiThresholds, inventoryDaily] = await Promise.all([
    apiSelect("v_organizations", { order: "org_key", ascending: true }),
    apiSelect("v_org_connections", { order: "org_key", ascending: true }),
    apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
    // Every row, page by page: three years of three organizations is more than one page.
    apiSelectAll("v_daily_kpis", {
      order: "full_date",
      ascending: true,
      filters: [
        { op: "gte", col: "full_date", val: from },
        { op: "lte", col: "full_date", val: until },
      ],
    }),
    optional(apiSelect("v_target_vs_actual", { order: "target_month_key", ascending: false, limit: 60 })),
    optional(apiSelectAll("v_inventory_current", { order: "product_name", ascending: true })),
    // Financial calculation layer (database update 57). Before it is applied these reads fail and the page uses the
    // same definitions from lib/finance.js with the default policy, no approved targets and no inventory turnover.
    optional(apiSelect("v_financial_policy", { order: "org_code", ascending: true })),
    optional(apiSelect("v_kpi_targets", { order: "target_month", ascending: true, limit: 2000 })),
    optional(apiSelect("v_kpi_thresholds", { order: "scope", ascending: true })),
    optional(
      apiSelectAll("v_inventory_daily", {
        order: "full_date",
        ascending: true,
        filters: [
          { op: "gte", col: "full_date", val: bounds.from },
          { op: "lte", col: "full_date", val: bounds.to },
        ],
      }),
    ),
  ]);
  const codes = organizations.map((o) => o.org_code);
  const [batches, reconciliation, newest, held, freshness] = await Promise.all([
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
    // When new records last arrived, per store (database update 59); null before it is applied.
    optional(apiRpc("data_freshness_v1")),
  ]);
  const lastDataDay = {};
  const firstDataDay = {};
  codes.forEach((code, i) => {
    const last = newest[2 * i]?.[0];
    const first = newest[2 * i + 1]?.[0];
    if (last) lastDataDay[code] = last.full_date;
    if (first) firstDataDay[code] = first.full_date;
  });
  // Net sales after returns wherever the database provides it (migration 40).
  const recognized = recognizedRows(dailyKpis);
  let heldByOrg = null;
  if (held && held.every((n) => n != null)) {
    heldByOrg = Object.fromEntries(codes.map((code, i) => [code, held[i]]));
  }
  return { organizations, connections, checkpoints, dailyKpis: recognized.rows, recognized: recognized.recognized, batches, reconciliation, lastDataDay, firstDataDay, heldByOrg, targets, inventory, policy, kpiTargets, kpiThresholds, inventoryDaily, freshness };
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
    targets: demo.targetsVsActual,
    inventory: demo.inventory,
    heldByOrg: isAdmin ? heldByOrg : null,
  };
}

export default function ExecutiveScreen() {
  const { role, displayName } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const { rangeKey, setRangeKey, pick, setPick, bounds: periodBounds } = usePeriod(today, "30d");
  const [sort, setSort] = useState("sales");
  const [shareMetric, setShareMetric] = useState("sales"); // sales | profit
  const [openKpi, setOpenKpi] = useState(null);
  const [state, setState] = useState({ status: "loading", data: null, error: null, at: null });

  // Re-read when a store pushes a change (lib/live.js); such a re-read keeps the page as it is until new data arrives.
  const liveTick = useLiveTick({ enabled: source !== "demo" });
  const lastLiveTick = useRef(liveTick);
  useEffect(() => {
    const quiet = lastLiveTick.current !== liveTick;
    lastLiveTick.current = liveTick;
    let cancelled = false;
    async function load() {
      if (!quiet) setState((s) => ({ ...s, status: "loading", error: null }));
      try {
        const data = source === "demo" ? loadDemo(today, isAdmin) : await loadLive(periodBounds, isAdmin, today);
        if (!cancelled) setState({ status: "ready", data, error: null, at: new Date() });
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "The Executive Dashboard"), at: null });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, periodBounds, isAdmin, liveTick]);

  // "All time" starts at the first day with data, so the charts do not run from the year 2000.
  const bounds = useMemo(() => {
    if (!periodBounds.allTime || !state.data) return periodBounds;
    const from = shownFrom(periodBounds, state.data.dailyKpis || []);
    return { ...periodBounds, from, days: daysBetween(from, periodBounds.to) + 1 };
  }, [periodBounds, state.data]);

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
  const fin = view?.finance;
  const ch = view?.kpis.change;
  const live = view ? view.health.filter((s) => s.sales) : [];
  const lastDay = useMemo(
    () => Object.fromEntries((view?.health || []).filter((h) => h.lastDataDay).map((h) => [h.org_code, h.lastDataDay])),
    [view],
  );
  const mtd = useMemo(() => (state.data ? monthToDate(state.data.dailyKpis, state.data.targets, today, lastDay) : []), [state.data, today, lastDay]);
  const risks = useMemo(() => (state.data?.inventory ? stockRisks(state.data.inventory) : null), [state.data]);
  const attention = useMemo(
    () => (view ? attentionItems({ health: view.health, mtd, risks, names: orgNames }) : []),
    [view, mtd, risks, orgNames],
  );
  const scorecard = [...(view?.health || [])].sort((a, b) =>
    sort === "name" ? String(a.org_name).localeCompare(String(b.org_name)) : (b.sales?.net_sales_php || 0) - (a.sales?.net_sales_php || 0),
  );
  const why = view?.kpis.why || {};
  const whyText = (code) => {
    const w = why[code];
    if (!w) return null;
    if (w.reason === "behind") return `data stops on ${shortDay(w.day)}`;
    if (w.reason === "new") return `data starts on ${shortDay(w.day)}`;
    if (w.reason === "no_previous") return "no sales in the previous period";
    if (w.reason === "all_time") return "all time has no earlier period";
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
  const comparedNote = bounds.noPrevious
    ? "All time has no earlier period to compare with"
    : view && view.kpis.compared.length
      ? `vs ${bounds.prevLabel}${view.kpis.notCompared.length ? `, ${view.kpis.compared.map((c) => orgNames[c] || c).join(" and ")} only` : ""}`
      : "No organization can be compared with the previous period";
  const total = live.reduce((a, s) => a + (s.sales?.net_sales_php || 0), 0);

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
              <LayoutGrid size={16} aria-hidden="true" /> Open OLAP Explorer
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
              <Badge tone={FRESH_TONE[view.freshness.state]} title="The warehouse sync is scheduled twice an hour (7 and 37 minutes past); GitHub can start a run late, so up to 3 hours still counts as up to date. New data is the last time a sync brought new records; a quiet store can go hours without any.">
                Warehouse {view.freshness.label.toLowerCase()}
                {view.freshness.at ? ` · checked ${agoLabel(view.freshness.at, now)}` : ""}
                {view.freshness.newestAt ? ` · new data ${agoLabel(view.freshness.newestAt, now)}` : ""}
              </Badge>
            ) : null}
            <DataSourceBar source={source} setSource={setSource} note="" />
          </>
        }
      >
        <PeriodPicker value={rangeKey} onChange={setRangeKey} pick={pick} onPickChange={setPick} today={today} />
      </PeriodStrip>
      {source === "demo" ? <DemoBanner /> : null}

      {state.status === "error" ? (
        <MissingSourceNotice message={state.error?.text} onUseDemo={DEMO_ENABLED ? () => setSource("demo") : undefined} />
      ) : null}

      {view ? (
        <>
          {/* 1. The seven executive KPIs, then total sales. Every figure comes from the financial calculation layer
              (lib/finance.js); each card opens its detail: previous period, target, thresholds, causes, actions,
              organizations and data completeness. */}
          <div className="kpi-grid four">
            {fin.kpis.map((kp) => {
              const st = STATUS_BADGE[kp.status];
              const chg = changeText(kp);
              return (
                <Kpi
                  key={kp.code}
                  label={kp.label}
                  value={kp.unit === "money" ? (kp.value == null ? "N/A" : displayMoney(kp.value)) : fmtKpi(kp, kp.value)}
                  note={kp.code === "net_sales_growth_pct" && kp.value != null ? comparedNote : kpiNote(kp, chg)}
                  noteTone={kpiTone(kp)}
                  hint={`${kp.formula}.${kp.availability === "partial" ? " Some organizations do not send every input: open Details." : ""}`}
                  icon={KPI_ICON[kp.code]}
                  tone={KPI_TONE[kp.code]}
                  badge={kp.status === "no_target" ? null : st ? { tone: st.tone, text: kp.target == null ? st.text : `${st.text} · target ${fmtKpi(kp, kp.target)}` } : null}
                  onOpen={() => setOpenKpi(kp.code)}
                />
              );
            })}
            <Kpi
              label="Total sales"
              value={displayMoney(k.gross_php)}
              note="Gross sales: every completed sale at its price, before discounts and returns"
              hint="Gross sales: quantity × price. Tax and shipping are not part of it."
              icon={ShoppingBag}
            />
          </div>
          {view.kpis.notCompared.length && !bounds.noPrevious ? (
            <p className="fine-print">
              Net sales include every organization. Growth leaves out{" "}
              {view.kpis.notCompared.map((c) => `${orgNames[c] || c} (${whyText(c)})`).join(" and ")}, so a gap in the data never
              reads as a fall or a rise.
            </p>
          ) : null}

          {/* 2. Visual comparison: shared sales trend + store share donut. */}
          <div className="dashboard-grid">
            <section className="card trend-panel">
              <CardHead title="Net sales by organization" subtitle={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)} · every organization on one chart, by day, week, month or year, in pesos or as % of its best point`} />
              <StoreMultiples byOrg={view.byOrg} names={orgNames} average />
            </section>
            <div className="dashboard-side">
              <section className="card">
                <CardHead
                  title="Organization share"
                  subtitle={shareMetric === "sales" ? "Share of net sales in the period" : "Share of gross profit in the period"}
                  action={
                    <div className="olap-row" style={{ gap: "4px" }}>
                      <button type="button" className={shareMetric === "sales" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setShareMetric("sales")}>
                        Sales
                      </button>
                      <button type="button" className={shareMetric === "profit" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setShareMetric("profit")}>
                        Profit
                      </button>
                    </div>
                  }
                />
                {(() => {
                  const shareData = live
                    .map((s) => ({
                      name: s.org_name,
                      value: Math.max(0, Number((shareMetric === "sales" ? s.sales?.net_sales_php : s.sales?.gross_profit_php) || 0)),
                    }))
                    .filter((d) => d.value > 0);
                  const shareTotal = shareData.reduce((acc, d) => acc + d.value, 0);
                  return shareData.length ? (
                    <>
                      <EChartBox
                        height={260}
                        ariaLabel="Organization share donut chart"
                        option={{
                          tooltip: {
                            trigger: "item",
                            formatter: (p) => `${p.name}: ${displayMoney(p.value, { exact: true })} (${p.percent}%)`,
                          },
                          legend: { top: 0, type: "scroll" },
                          series: [
                            {
                              name: shareMetric === "sales" ? "Net sales" : "Gross profit",
                              type: "pie",
                              radius: ["44%", "74%"],
                              center: ["50%", "57%"],
                              itemStyle: { borderRadius: 4, borderWidth: 2 },
                              label: { formatter: "{d}%", fontSize: 12, fontWeight: 600 },
                              data: shareData,
                            },
                          ],
                        }}
                      />
                      {shareTotal > 0 ? <p className="muted small mt-2">Total {displayMoney(shareTotal)}</p> : null}
                    </>
                  ) : (
                    <p className="muted small">No {shareMetric === "sales" ? "sales" : "gross profit"} data in this period.</p>
                  );
                })()}
              </section>
            </div>
          </div>

          {/* 3. Are we on track this month, and what needs a decision. */}
          <div className="dashboard-grid">
            <section className="card trend-panel">
              <CardHead
                title="This month against target"
                subtitle={
                  mtd.length
                    ? `Net sales from 1 ${shortDay(mtd[0].month + "-01").split(" ")[1]} to yesterday, and where each organization lands at its current pace`
                    : "Month-to-date net sales against each organization's target"
                }
              />
              <MtdBars rows={mtd} names={orgNames} money={(v) => displayMoney(v)} />
            </section>
            <div className="dashboard-side">
              <section className="card">
                <CardHead title="Needs your attention" subtitle={attention.length ? `${attention.length} item${attention.length === 1 ? "" : "s"}, most serious first` : view.headline.text} />
                {attention.length ? (
                  <ul className="health-list">
                    {attention.slice(0, 6).map((a) => (
                      <li key={a.text}>
                        <CircleAlert size={18} className={a.level === "high" ? "error" : a.level === "medium" ? "health-warn" : "health-off"} aria-hidden="true" />
                        <strong>{a.kind === "data" ? "Data" : a.kind === "target" ? "Target" : "Stock"}</strong>
                        <p>{a.text}</p>
                      </li>
                    ))}
                  </ul>
                ) : (
                  <p className="small">Nothing needs a decision: organizations are syncing, targets are on pace and no selling product is out of stock.</p>
                )}
                <p className="mt-3">
                  <Link className="btn btn-ghost" href="/action-center">
                    Open the Action Center
                  </Link>
                </p>
              </section>
            </div>
          </div>

          {/* 3a. What the numbers show: findings from the financial layer, each with its evidence. Causes are
              possibilities to check, never findings. */}
          {fin.insights.length ? (
            <section className="card">
              <CardHead
                title="What the numbers show"
                subtitle={`${fin.insights.length} finding${fin.insights.length === 1 ? "" : "s"} for ${dayLabel(bounds.from)} – ${dayLabel(bounds.to)}, most serious first`}
              />
              <ul className="health-list">
                {fin.insights.slice(0, 8).map((i) => (
                  <li key={`${i.code}-${i.org}`}>
                    <CircleAlert size={18} className={i.severity === "high" ? "error" : i.severity === "medium" ? "health-warn" : "health-off"} aria-hidden="true" />
                    <strong>{i.title}</strong>
                    <p>
                      {i.evidence}
                      {i.impact ? ` ${i.impact}` : ""}
                    </p>
                    <p className="small muted">
                      Possible causes to check: {i.causes.join("; ").toLowerCase()}. Next step: {i.action} Owner: {i.department}. Follow-up:{" "}
                      {kpiDefinition(i.followUp)?.label || i.followUp}.
                    </p>
                  </li>
                ))}
              </ul>
            </section>
          ) : null}

          {/* 3b. Why profit changed (diagnostic): only stores whose data covers both periods, as for growth. */}
          {source === "warehouse" && view.kpis.compared.length ? (
            <ProfitBridgePanel from={bounds.from} to={bounds.to} prevFrom={bounds.prevFrom} prevTo={bounds.prevTo} orgCodes={view.kpis.compared} />
          ) : null}

          {/* 4. The detail, one row per store. */}
          <section className="card">
            <CardHead
              title="Organization scorecard"
              subtitle="Sales for the period and change against the previous period"
              action={
                <label className="field scorecard-sort">
                  <span>Sort by</span>
                  <select value={sort} onChange={(e) => setSort(e.target.value)}>
                    <option value="sales">Net sales</option>
                    <option value="name">Organization</option>
                  </select>
                </label>
              }
            />
            <div className="table-wrap" role="region" aria-label="Organization scorecard" tabIndex={0}>
              <table>
                <thead>
                  <tr>
                    <th scope="col">Organization</th>
                    <th scope="col" className="r">Net sales</th>
                    <th scope="col" className="r">Growth</th>
                    <th scope="col" className="r">Gross margin</th>
                    <th scope="col" className="r">Month vs target</th>
                    <th scope="col">Data through</th>
                  </tr>
                </thead>
                <tbody>
                  {scorecard.map((s) => {
                    const g = changeOf(s.org_code);
                    const m = mtd.find((x) => x.org_code === s.org_code);
                    return (
                      <tr key={s.org_code}>
                        <th scope="row">
                          <Link className="table-link" href={`/organizations?org=${encodeURIComponent(s.org_code)}`}>
                            {s.org_name}
                          </Link>
                          <small>{s.org_code}</small>
                        </th>
                        <td className="r">{s.sales ? displayMoney(s.sales.net_sales_php) : "–"}</td>
                        <td className="r" title={whyText(s.org_code) || undefined}>
                          {g == null ? <span className="muted">{whyText(s.org_code) ? "Not compared" : "–"}</span> : signed(g)}
                        </td>
                        <td className="r">{s.sales?.gross_margin_pct == null ? "N/A" : pctValue(s.sales.gross_margin_pct)}</td>
                        <td className="r">
                          {!m ? <span className="muted">No target</span> : m.state === "no_data" ? <span className="muted">No data yet</span> : `${(m.attainmentSoFar * 100).toFixed(0)}% so far`}
                        </td>
                        <td>
                          {s.lastDataDay ? shortDay(s.lastDataDay) : "No data yet"}
                          {s.state === "attention" ? <small className="health-warn">Needs attention</small> : null}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </section>
          {openKpi ? (
            <KpiDetailDialog
              kpiCode={openKpi}
              finance={fin}
              names={orgNames}
              periodLabel={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)}`}
              prevLabel={bounds.noPrevious ? null : bounds.prevLabel}
              lastDataDay={lastDay}
              onClose={() => setOpenKpi(null)}
            />
          ) : null}
        </>
      ) : state.status === "loading" ? (
        <p className="muted">Loading…</p>
      ) : null}
    </>
  );
}
