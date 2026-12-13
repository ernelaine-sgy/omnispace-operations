"use client";

import { useEffect, useMemo, useState } from "react";
import { AlertTriangle, Info } from "lucide-react";
import { getSupabase } from "../lib/supabase";
import { CHANNELS, ORGS } from "../lib/config";
import { addDays, compact, day, int, manilaToday, money, pct, relative, signedPct } from "../lib/format";
import { channelShares, dailySeries, explainError, growthPct, loadDashboard, summarize } from "../lib/reporting";
import PageHeader from "./PageHeader";

const PERIODS = [
  { id: "7d", label: "Last 7 days", days: 7 },
  { id: "30d", label: "Last 30 days", days: 30 },
  { id: "90d", label: "Last 90 days", days: 90 },
  { id: "365d", label: "Last 12 months", days: 365 },
  { id: "730d", label: "Last 24 months", days: 730 },
];
function periodRange(id, today) {
  const p = PERIODS.find((x) => x.id === id) || PERIODS[1];
  return { from: addDays(today, -(p.days - 1)), to: today };
}

function Kpi({ label, value, note, tone, testid }) {
  return (
    <div className="kpi" data-testid={testid}>
      <div className="kpi-label">{label}</div>
      <div className="kpi-value">{value}</div>
      {note ? <div className={`kpi-note ${tone || ""}`}>{note}</div> : null}
    </div>
  );
}

const growthNote = (g) => (g === null ? "No sales in the previous period" : `${signedPct(g)} vs previous period`);
const growthTone = (g) => (g === null ? "" : g >= 0 ? "good" : "bad");

/** A1: how a cost measure is shown. Never a 0 when cost is unknown. */
function costValue(s, value, fmt) {
  if (s.costStatus === "no_sales") return "–";
  if (s.costStatus === "not_tracked") return "Not tracked";
  return fmt(value);
}
function coverageNote(s) {
  if (s.costStatus === "not_tracked") return "No cost recorded for these sales";
  if (s.costStatus === "partial") return `Covers ${pct(s.costCoveragePct)} of net sales (costed sales only)`;
  if (s.costStatus === "tracked") return "All net sales have a cost";
  return null;
}

function TrendChart({ series }) {
  const W = 760, H = 220, top = 12, bottom = 26, left = 4;
  const max = Math.max(1, ...series.map((p) => p.netSales));
  const slot = (W - left) / Math.max(1, series.length);
  const y = (v) => top + (H - top - bottom) * (1 - v / max);
  const ticks = series.length <= 14 ? 1 : Math.ceil(series.length / 7);
  return (
    <svg viewBox={`0 0 ${W} ${H}`} className="chart" role="img" aria-label="Net sales per day">
      {[0, 0.5, 1].map((f) => (
        <g key={f}>
          <line x1="0" x2={W} y1={y(max * f)} y2={y(max * f)} className="grid" />
          <text x="2" y={y(max * f) - 3} className="axis">{compact(max * f)}</text>
        </g>
      ))}
      {series.map((p, i) => (
        <g key={p.day}>
          <rect className="bar" x={left + i * slot + slot * 0.15} width={Math.max(1, slot * 0.7)} y={y(p.netSales)} height={H - bottom - y(p.netSales)}>
            <title>{`${day(p.day)}: ${money(p.netSales)}`}</title>
          </rect>
          {i % ticks === 0 ? <text x={left + i * slot + slot / 2} y={H - 8} textAnchor="middle" className="axis">{p.day.slice(5)}</text> : null}
        </g>
      ))}
    </svg>
  );
}

function ChannelCards({ shares }) {
  return (
    <div className="channels" data-testid="channels">
      {shares.map((c) => (
        <div key={c.channel} className={`channel channel-${c.channel.toLowerCase().replace(/[^a-z]/g, "")}`} data-testid={`channel-${c.channel}`}>
          <div className="channel-head">
            <span className="channel-name">{c.channel}</span>
            <span className="muted small">{int(c.orders)} orders · {money(c.netSales)}</span>
          </div>
          <div className="share-row"><span className="muted small">Orders</span><div className="share-bar"><span style={{ width: `${c.ordersSharePct}%` }} /></div><span className="share-num">{pct(c.ordersSharePct)}</span></div>
          <div className="share-row"><span className="muted small">Net sales</span><div className="share-bar"><span style={{ width: `${c.netSalesSharePct}%` }} /></div><span className="share-num">{pct(c.netSalesSharePct)}</span></div>
          {c.channel === "Unmapped" ? <p className="muted small channel-foot">Sales whose store does not record walk-in vs online. Kept separate, never guessed.</p> : null}
        </div>
      ))}
    </div>
  );
}

function freshness(conn, orgMeta) {
  if (orgMeta?.pending) return { tone: "muted", text: "Not connected (pending)" };
  if (!conn) return { tone: "muted", text: "No connection" };
  if (!conn.is_enabled) return { tone: "muted", text: conn.last_success_at ? `Paused · last synced ${relative(conn.last_success_at)}` : "Not enabled yet" };
  if (!conn.last_success_at) return { tone: "warn", text: "Never synced" };
  const tone = conn.status === "ok" ? "good" : conn.status === "stale" ? "warn" : "bad";
  return { tone, text: `${conn.status === "ok" ? "Synced" : conn.status === "stale" ? "Stale · synced" : "Failing · last synced"} ${relative(conn.last_success_at)}` };
}

export default function DashboardView() {
  const today = manilaToday();
  const [periodId, setPeriodId] = useState("30d");
  const [orgCode, setOrgCode] = useState("");
  const [state, setState] = useState({ loading: true, error: null, data: null });
  const range = useMemo(() => periodRange(periodId, today), [periodId, today]);

  useEffect(() => {
    let cancelled = false;
    setState((s) => ({ ...s, loading: true, error: null }));
    loadDashboard(getSupabase(), { ...range, orgCode: orgCode || null })
      .then((data) => !cancelled && setState({ loading: false, error: null, data }))
      .catch((e) => !cancelled && setState({ loading: false, error: explainError(e), data: null }));
    return () => { cancelled = true; };
  }, [range, orgCode]);

  const view = useMemo(() => {
    const d = state.data;
    if (!d) return null;
    const cur = summarize(d.cur);
    const prev = summarize(d.before);
    const byOrg = d.orgs
      .filter((o) => !orgCode || o.org_code === orgCode)
      .map((o) => {
        const rows = d.cur.filter((r) => r.org_code === o.org_code);
        const t = d.targets.filter((x) => x.org_code === o.org_code && x.metric === "net_sales").sort((a, b) => b.target_month_key - a.target_month_key)[0];
        return { org: o, meta: ORGS[o.org_code], s: summarize(rows), target: t || null, conn: d.conns.find((c) => c.org_code === o.org_code) };
      });
    return { cur, prev, byOrg, series: dailySeries(d.cur, range.from, range.to), shares: channelShares(d.shares, CHANNELS), targets: d.targets };
  }, [state.data, orgCode, range]);

  const notTrackedOrgs = view ? view.byOrg.filter((x) => x.s.costStatus === "not_tracked").map((x) => x.meta?.name || x.org.org_name) : [];
  const everSynced = state.data ? state.data.conns.some((c) => c.last_success_at) : false;

  return (
    <>
      <PageHeader title="Dashboard" subtitle="Company-wide and organization KPIs from the central warehouse" />
      <section className="toolbar" aria-label="Filters">
        <label>Period
          <select value={periodId} onChange={(e) => setPeriodId(e.target.value)} data-testid="period">
            {PERIODS.map((p) => <option key={p.id} value={p.id}>{p.label}</option>)}
          </select>
        </label>
        <label>Organization
          <select value={orgCode} onChange={(e) => setOrgCode(e.target.value)} data-testid="org">
            <option value="">All organizations</option>
            {Object.entries(ORGS).map(([code, o]) => <option key={code} value={code} disabled={o.pending}>{o.name}{o.pending ? " (pending)" : ""}</option>)}
          </select>
        </label>
        <span className="muted small">{day(range.from)} – {day(range.to)} · Completed orders · PHP</span>
      </section>

      {state.error ? (
        <section className="card notice" role="alert" data-testid="dash-error"><AlertTriangle size={20} aria-hidden="true" /><div><h2>Dashboard unavailable</h2><p className="muted">{state.error}</p></div></section>
      ) : state.loading && !view ? (
        <p className="muted">Loading…</p>
      ) : view ? (
        <>
          <section className="fresh" aria-label="Data freshness" data-testid="freshness">
            {state.data.orgs.map((o) => {
              const f = freshness(state.data.conns.find((c) => c.org_code === o.org_code), ORGS[o.org_code]);
              return <span key={o.org_code} className={`fresh-item ${f.tone}`}><span className="dot" aria-hidden="true" />{ORGS[o.org_code]?.short || o.org_code}: {f.text}</span>;
            })}
          </section>

          {view.cur.days === 0 ? (
            <section className="card notice" data-testid="dash-empty"><Info size={20} aria-hidden="true" /><div>
              <h2>No sales in this period</h2>
              <p className="muted">{everSynced ? "Try a longer period or another organization." : "No data has been synced into the warehouse yet. It fills after the first sync (deployment decisions D23–D25 are pending)."}</p>
            </div></section>
          ) : (
            <>
              <section className="kpis" aria-label="Key figures">
                <Kpi testid="kpi-net-sales" label="Net sales" value={money(view.cur.netSales)} note={growthNote(growthPct(view.cur.netSales, view.prev.netSales))} tone={growthTone(growthPct(view.cur.netSales, view.prev.netSales))} />
                <Kpi testid="kpi-orders" label="Orders" value={int(view.cur.orders)} note={growthNote(growthPct(view.cur.orders, view.prev.orders))} tone={growthTone(growthPct(view.cur.orders, view.prev.orders))} />
                <Kpi testid="kpi-aov" label="Average order value" value={money(view.cur.avgOrderValue)} note={`${int(view.cur.units)} units`} />
                <Kpi testid="kpi-gross-profit" label="Gross profit" value={costValue(view.cur, view.cur.grossProfit, money)} note={coverageNote(view.cur)} tone={view.cur.costStatus === "partial" ? "warn" : ""} />
                <Kpi testid="kpi-margin" label="Gross margin" value={costValue(view.cur, view.cur.grossMarginPct, (v) => pct(v))} note={view.cur.costStatus === "not_tracked" || view.cur.costStatus === "no_sales" ? null : "Gross profit ÷ net sales of costed lines"} />
                <Kpi testid="kpi-coverage" label="Cost coverage" value={view.cur.costStatus === "no_sales" ? "–" : pct(view.cur.costCoveragePct)} note={view.cur.costStatus === "not_tracked" ? "Cost not tracked" : `${money(view.cur.netSalesCosted)} of net sales costed`} />
                <Kpi testid="kpi-returns" label="Return rate" value={pct(view.cur.returnRatePct)} note={`${int(view.cur.returnedUnits)} units returned · ${money(view.cur.refunds)} refunded`} />
                <Kpi testid="kpi-discount" label="Discount rate" value={pct(view.cur.discountRatePct)} note={`${money(view.cur.discounts)} of ${money(view.cur.gross)} gross`} />
              </section>

              {view.cur.costStatus === "partial" || view.cur.costStatus === "not_tracked" ? (
                <section className="card notice warn" data-testid="a1-note"><Info size={20} aria-hidden="true" /><div>
                  <h2>Cost information is incomplete</h2>
                  <p className="muted">
                    Gross profit and margin are calculated only from sales that have a recorded cost
                    ({pct(view.cur.costCoveragePct)} of net sales in this view). Missing costs are never counted as zero.
                    {notTrackedOrgs.length ? ` Cost is not tracked by: ${notTrackedOrgs.join(", ")}.` : ""}
                  </p>
                </div></section>
              ) : null}

              <section className="card">
                <h2>Net sales per day</h2>
                <TrendChart series={view.series} />
              </section>

              <section className="card">
                <h2>Walk-in vs online{orgCode ? ` · ${ORGS[orgCode]?.name || orgCode}` : " · company-wide"}</h2>
                <p className="muted small">Whole months {range.from.slice(0, 7)} to {range.to.slice(0, 7)} (channel shares are kept per month), by orders and by net sales. Shares add up to 100%.</p>
                <ChannelCards shares={view.shares} />
              </section>

              <section className="card">
                <h2>Organizations</h2>
                <div className="scroll">
                  <table className="data" data-testid="org-table">
                    <thead><tr><th>Organization</th><th className="r">Net sales</th><th className="r">Orders</th><th className="r">Avg order</th><th className="r">Gross profit</th><th className="r">Margin</th><th className="r">Cost coverage</th><th className="r">Target ({range.to.slice(0, 7)})</th><th>Data</th></tr></thead>
                    <tbody>
                      {view.byOrg.map(({ org, meta, s, target, conn }) => {
                        const f = freshness(conn, meta);
                        return (
                          <tr key={org.org_code} data-testid={`org-row-${org.org_code}`}>
                            <td><span className="swatch" style={{ background: meta?.color }} aria-hidden="true" />{meta?.name || org.org_name}</td>
                            <td className="r">{meta?.pending ? "–" : money(s.netSales)}</td>
                            <td className="r">{meta?.pending ? "–" : int(s.orders)}</td>
                            <td className="r">{money(s.avgOrderValue)}</td>
                            <td className="r">{costValue(s, s.grossProfit, money)}</td>
                            <td className="r">{costValue(s, s.grossMarginPct, (v) => pct(v))}</td>
                            <td className="r">{s.costStatus === "no_sales" ? "–" : pct(s.costCoveragePct)}</td>
                            <td className="r">{target ? `${pct(target.attainment_pct)} of ${money(target.target_amount_php)}` : <span className="muted">No target</span>}</td>
                            <td><span className={`fresh-item ${f.tone}`}><span className="dot" aria-hidden="true" />{f.text}</span></td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              </section>

              <section className="card" data-testid="targets">
                <h2>Targets</h2>
                {view.targets.length === 0 ? (
                  <p className="muted">No monthly targets in this period. Neither connected store sends targets yet (their adapters report <code>supports.targets = false</code>).</p>
                ) : (
                  <table className="data"><thead><tr><th>Month</th><th>Organization</th><th>Metric</th><th className="r">Target</th><th className="r">Actual</th><th className="r">Attainment</th></tr></thead>
                    <tbody>{view.targets.map((t) => (
                      <tr key={`${t.org_code}-${t.target_month_key}-${t.metric}`}>
                        <td>{t.year_month}</td><td>{ORGS[t.org_code]?.name || t.org_code}</td><td>{t.metric.replace("_", " ")}</td>
                        <td className="r">{t.metric === "orders" ? int(t.target_amount_php) : money(t.target_amount_php)}</td>
                        <td className="r">{t.actual === null ? "–" : t.metric === "orders" ? int(t.actual) : money(t.actual)}{t.metric === "gross_profit" && t.cost_coverage_pct !== null && t.cost_coverage_pct < 99.95 ? <span className="muted small"> ({pct(t.cost_coverage_pct)} costed)</span> : null}</td>
                        <td className="r">{pct(t.attainment_pct)}</td>
                      </tr>))}</tbody>
                  </table>
                )}
              </section>
              <p className="muted small">Figures come from the warehouse's reporting layer. Last refreshed with each sync. {state.loading ? "Updating…" : ""}</p>
            </>
          )}
        </>
      ) : null}
    </>
  );
}
