"use client";

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { ArrowRight } from "lucide-react";
import PageHeader from "./PageHeader";
import {
  DataSourceBar,
  DemoBanner,
  MissingSourceNotice,
  StatusBadge,
} from "./DataSourceBar";
import {
  DATE_RANGES,
  apiSelect,
  dateBounds,
  explainApiError,
  groupDailyTrend,
  manilaToday,
  summarizeDailyKpis,
} from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { compact, countFmt, dateTimeLabel, dayLabel, displayMoney, monthLabel, pctValue } from "../lib/format";

function KpiCard({ label, value, note, tone }) {
  return (
    <div className="kpi">
      <div className="kpi-label">{label}</div>
      <div className="kpi-value">{value}</div>
      {note ? <div className={`kpi-note ${tone || ""}`}>{note}</div> : null}
    </div>
  );
}

function DailySalesChart({ series, currency }) {
  if (!series.length) return <p className="muted small">No daily sales in this period.</p>;
  const W = 760;
  const H = 200;
  const top = 14;
  const bottom = 26;
  const max = Math.max(1, ...series.map((d) => d.net_sales_php));
  const slot = W / series.length;
  const bw = Math.max(2, Math.min(28, slot * 0.65));
  const y = (v) => top + (H - top - bottom) * (1 - v / max);
  const labelEvery = Math.max(1, Math.ceil(series.length / 7));

  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Company daily net sales" className="chart">
      {[0, 0.5, 1].map((f) => (
        <g key={f}>
          <line x1="0" x2={W} y1={y(max * f)} y2={y(max * f)} className="grid" />
          <text x="2" y={y(max * f) - 3} className="axis">
            {compact(max * f)}
          </text>
        </g>
      ))}
      {series.map((d, i) => {
        const x = i * slot + (slot - bw) / 2;
        const h = Math.max(1, H - bottom - y(d.net_sales_php));
        return (
          <g key={d.date}>
            <rect x={x} y={y(d.net_sales_php)} width={bw} height={h} className="bar" rx="2">
              <title>{`${dayLabel(d.date)}: ${displayMoney(d.net_sales_php, { currency, exact: true })} (${d.orders} orders)`}</title>
            </rect>
            {i % labelEvery === 0 ? (
              <text x={x + bw / 2} y={H - 8} textAnchor="middle" className="axis">
                {d.date.slice(5)}
              </text>
            ) : null}
          </g>
        );
      })}
    </svg>
  );
}

export default function DashboardScreen() {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [currency, setCurrency] = useState("PHP");
  const [rangeKey, setRangeKey] = useState("30d");
  const [state, setState] = useState({ status: "loading", data: null, error: null });

  const bounds = useMemo(() => dateBounds(rangeKey, today), [rangeKey, today]);

  // Re-read when a store pushes a change (lib/live.js); such a re-read keeps the page as it is until new data arrives.
  const liveTick = useLiveTick({ enabled: source !== "demo" });
  const lastLiveTick = useRef(liveTick);
  useEffect(() => {
    const quiet = lastLiveTick.current !== liveTick;
    lastLiveTick.current = liveTick;
    let cancelled = false;
    async function load() {
      if (!quiet) setState({ status: "loading", data: null, error: null });
      if (source === "demo") {
        const demo = createDemoStore(today);
        if (!cancelled) setState({ status: "ready", data: demo, error: null });
        return;
      }
      try {
        const [organizations, connections, checkpoints, dailyKpis, targetsVsActual, channelCompany] =
          await Promise.all([
            apiSelect("v_organizations", { order: "org_key", ascending: true }),
            apiSelect("v_org_connections", { order: "org_key", ascending: true }),
            apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
            apiSelect("v_daily_kpis", {
              order: "full_date",
              ascending: true,
              limit: 2000,
              filters: [
                { op: "gte", col: "full_date", val: bounds.from },
                { op: "lte", col: "full_date", val: bounds.to },
              ],
            }),
            apiSelect("v_target_vs_actual", { order: "target_month_key", ascending: false, limit: 120 }),
            apiSelect("v_channel_share_monthly_company", { order: "year_month", ascending: false, limit: 60 }),
          ]);
        if (!cancelled) {
          setState({
            status: "ready",
            data: { organizations, connections, checkpoints, dailyKpis, targetsVsActual, channelCompany },
            error: null,
          });
        }
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "Company dashboard") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds.from, bounds.to, liveTick]);

  const d = state.data;
  const filteredKpis = useMemo(() => {
    if (!d?.dailyKpis) return [];
    return d.dailyKpis.filter((r) => r.full_date >= bounds.from && r.full_date <= bounds.to);
  }, [d, bounds]);

  const company = useMemo(() => summarizeDailyKpis(filteredKpis), [filteredKpis]);
  const trend = useMemo(() => groupDailyTrend(filteredKpis), [filteredKpis]);

  const orgRows = useMemo(() => {
    if (!d?.organizations) return [];
    return d.organizations.map((org) => {
      const rows = filteredKpis.filter((r) => r.org_code === org.org_code);
      const summary = summarizeDailyKpis(rows);
      const conn = (d.connections || []).find((c) => c.org_code === org.org_code);
      const latestCp = (d.checkpoints || [])
        .filter((cp) => cp.org_code === org.org_code && cp.last_success_at)
        .sort((a, b) => String(b.last_success_at).localeCompare(String(a.last_success_at)))[0];
      return { org, summary, conn, asOf: conn?.last_success_at || latestCp?.last_success_at || null };
    });
  }, [d, filteredKpis]);

  const latestChannelMonth = useMemo(() => {
    const rows = d?.channelCompany || [];
    if (!rows.length) return { month: null, rows: [] };
    const months = [...new Set(rows.map((r) => r.year_month))].sort();
    const month = months[months.length - 1];
    return { month, rows: rows.filter((r) => r.year_month === month) };
  }, [d]);

  const latestTargets = useMemo(() => {
    const rows = d?.targetsVsActual || [];
    if (!rows.length) return [];
    const months = [...new Set(rows.map((r) => r.year_month))].sort();
    const latest = months[months.length - 1];
    return rows.filter((r) => r.year_month === latest);
  }, [d]);

  return (
    <>
      <PageHeader
        title="Dashboard"
        subtitle={`Company-wide operations overview · ${dayLabel(bounds.from)} to ${dayLabel(bounds.to)}`}
      />

      <DataSourceBar
        source={source}
        setSource={setSource}
        currency={currency}
        setCurrency={setCurrency}
        note={`Amounts in ${currency} · Asia/Manila`}
      />
      {source === "demo" ? <DemoBanner /> : null}

      <div className="olap-toolbar">
        <div className="olap-seg" role="group" aria-label="Date range">
          {DATE_RANGES.map((r) => (
            <button
              key={r.key}
              type="button"
              className={rangeKey === r.key ? "on" : ""}
              onClick={() => setRangeKey(r.key)}
            >
              {r.label}
            </button>
          ))}
        </div>
        <span className="olap-spacer" />
        <Link href="/olap-explorer" className="btn-link">
          Open OLAP Explorer <ArrowRight size={15} aria-hidden="true" />
        </Link>
      </div>

      {state.status === "loading" ? <p className="muted">Loading dashboard…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load dashboard."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" && d ? (
        <>
          {/* Data as of / freshness strip */}
          <section className="card">
            <div className="section-head">
              <h2>Data as of &amp; Source Status</h2>
              <span className="muted small">Last good data preserved per organization if any store is offline</span>
            </div>
            <div className="freshness-grid">
              {orgRows.map(({ org, conn, asOf }) => (
                <div key={org.org_code} className="freshness-item">
                  <div className="olap-row">
                    <strong>{org.org_name}</strong>
                    <code className="small">{org.org_code}</code>
                    <StatusBadge value={org.registry_status} />
                  </div>
                  <div className="muted small">
                    {org.registry_status === "pending" ? (
                      org.registry_note || "Pending approval; no sync configured."
                    ) : (
                      <>
                        Sync: <StatusBadge value={conn?.status || "never_synced"} /> · Data as of{" "}
                        {asOf ? dateTimeLabel(asOf) : "Never synced"}
                      </>
                    )}
                  </div>
                </div>
              ))}
            </div>
          </section>

          {/* Headline KPI cards */}
          <section className="kpis" aria-label="Company KPIs">
            <KpiCard
              label="Net Sales"
              value={displayMoney(company.net_sales_php, { currency })}
              note={`${countFmt(company.orders)} completed orders · ${countFmt(company.units)} units`}
            />
            <KpiCard
              label="Avg Order Value"
              value={
                company.avg_order_value_php != null
                  ? displayMoney(company.avg_order_value_php, { currency, exact: true })
                  : "–"
              }
              note={`Gross ${displayMoney(company.gross_php, { currency })} · Discounts ${displayMoney(company.discount_php, { currency })}`}
            />
            <KpiCard
              label="Gross Profit (Costed Lines)"
              value={
                company.gross_profit_php != null
                  ? displayMoney(company.gross_profit_php, { currency })
                  : "Not tracked"
              }
              note={`Margin ${pctValue(company.gross_margin_pct, 2)} · Cost coverage ${pctValue(company.cost_coverage_pct, 1)}`}
              tone={company.cost_coverage_pct != null && company.cost_coverage_pct < 100 ? "" : "good"}
            />
            <KpiCard
              label="Operating Profit"
              value={
                company.operating_profit_php != null
                  ? displayMoney(company.operating_profit_php, { currency })
                  : "Not tracked"
              }
              note={`Expenses ${displayMoney(company.expenses_php, { currency })} · Refunds ${displayMoney(company.refund_php, { currency })}`}
            />
          </section>

          {/* Daily trend */}
          <section className="card">
            <div className="section-head">
              <h2>Daily Net Sales Trend</h2>
              <span className="muted small">{trend.length} active days</span>
            </div>
            <DailySalesChart series={trend} currency={currency} />
          </section>

          {/* Org comparison */}
          <section className="card">
            <div className="section-head">
              <h2>Organization Comparison</h2>
              <span className="muted small">
                Cost coverage is disclosed per org (A1); uncosted lines are never treated as zero cost
              </span>
            </div>
            <div className="scroll">
              <table>
                <thead>
                  <tr>
                    <th>Organization</th>
                    <th>Status</th>
                    <th className="r">Net Sales</th>
                    <th className="r">Orders</th>
                    <th className="r">AOV</th>
                    <th className="r">Gross Margin</th>
                    <th className="r">Cost Coverage</th>
                    <th className="r">Refunds</th>
                  </tr>
                </thead>
                <tbody>
                  {orgRows.map(({ org, summary }) => (
                    <tr key={org.org_code}>
                      <td>
                        <Link href={`/organizations?org=${encodeURIComponent(org.org_code)}`} className="table-link">
                          {org.org_name}
                        </Link>{" "}
                        <span className="muted small">({org.org_code})</span>
                      </td>
                      <td>
                        <StatusBadge value={org.registry_status} />
                      </td>
                      <td className="r">
                        {org.registry_status === "pending"
                          ? "–"
                          : displayMoney(summary.net_sales_php, { currency })}
                      </td>
                      <td className="r">{org.registry_status === "pending" ? "–" : countFmt(summary.orders)}</td>
                      <td className="r">
                        {summary.avg_order_value_php != null
                          ? displayMoney(summary.avg_order_value_php, { currency, exact: true })
                          : "–"}
                      </td>
                      <td className="r">
                        {summary.gross_margin_pct != null ? pctValue(summary.gross_margin_pct, 2) : "Not tracked"}
                      </td>
                      <td className="r">
                        {summary.cost_coverage_pct != null ? pctValue(summary.cost_coverage_pct, 1) : "–"}
                      </td>
                      <td className="r">
                        {org.registry_status === "pending" ? "–" : displayMoney(summary.refund_php, { currency })}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <div className="two">
            <section className="card">
              <div className="section-head">
                <h2>Latest Monthly Targets</h2>
                <span className="muted small">
                  {latestTargets[0]?.year_month ? monthLabel(latestTargets[0].year_month) : "No targets"}
                </span>
              </div>
              {latestTargets.length ? (
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Org</th>
                        <th>Metric</th>
                        <th className="r">Target</th>
                        <th className="r">Actual</th>
                        <th className="r">Attainment</th>
                      </tr>
                    </thead>
                    <tbody>
                      {latestTargets.map((t, i) => (
                        <tr key={`${t.org_code}-${t.metric}-${i}`}>
                          <td>{t.org_code}</td>
                          <td>{t.metric.replace(/_/g, " ")}</td>
                          <td className="r">
                            {t.metric === "orders"
                              ? countFmt(t.target_amount_php)
                              : displayMoney(t.target_amount_php, { currency })}
                          </td>
                          <td className="r">
                            {t.actual == null
                              ? "–"
                              : t.metric === "orders"
                                ? countFmt(t.actual)
                                : displayMoney(t.actual, { currency })}
                          </td>
                          <td className="r">{t.attainment_pct != null ? pctValue(t.attainment_pct, 1) : "–"}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : (
                <p className="muted small">No monthly targets loaded yet.</p>
              )}
            </section>

            <section className="card">
              <div className="section-head">
                <h2>Company Channel Share</h2>
                <span className="muted small">
                  {latestChannelMonth.month ? monthLabel(latestChannelMonth.month) : "No data"}
                </span>
              </div>
              {latestChannelMonth.rows.length ? (
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Channel</th>
                        <th className="r">Orders</th>
                        <th className="r">Order Share</th>
                        <th className="r">Net Sales</th>
                        <th className="r">Sales Share</th>
                      </tr>
                    </thead>
                    <tbody>
                      {latestChannelMonth.rows.map((c) => (
                        <tr key={c.channel_type}>
                          <td>{c.channel_type}</td>
                          <td className="r">{countFmt(c.orders)}</td>
                          <td className="r">{pctValue(c.orders_share_pct, 1)}</td>
                          <td className="r">{displayMoney(c.net_sales_php, { currency })}</td>
                          <td className="r">{pctValue(c.net_sales_share_pct, 1)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : (
                <p className="muted small">No channel breakdown available yet.</p>
              )}
            </section>
          </div>
        </>
      ) : null}
    </>
  );
}
