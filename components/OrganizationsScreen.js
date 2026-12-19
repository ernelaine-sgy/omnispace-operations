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

function OrgSparkline({ series }) {
  if (!series.length) return <p className="muted small">No daily sales in this period.</p>;
  const W = 720;
  const H = 90;
  const max = Math.max(1, ...series.map((d) => d.net_sales_php));
  const pts = series
    .map((d, i) => `${(i / Math.max(1, series.length - 1)) * W},${H - 6 - (H - 14) * (d.net_sales_php / max)}`)
    .join(" ");
  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Daily net sales trend" className="chart spark">
      <line x1="0" x2={W} y1={H - 6} y2={H - 6} className="grid" />
      <text x="2" y="12" className="axis">
        Peak {compact(max)}
      </text>
      <polyline points={pts} className="line" />
    </svg>
  );
}

export default function OrganizationsScreen({ initialOrg = "" }) {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [currency, setCurrency] = useState("PHP");
  const [rangeKey, setRangeKey] = useState("30d");
  const [selectedOrg, setSelectedOrg] = useState(initialOrg || "PSG");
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
        const [organizations, connections, sourceSystems, checkpoints, dailyKpis, targetsVsActual, channelMonthly, inventory] =
          await Promise.all([
            apiSelect("v_organizations", { order: "org_key", ascending: true }),
            apiSelect("v_org_connections", { order: "org_key", ascending: true }),
            apiSelect("v_source_systems", { order: "source_system_key", ascending: true }),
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
            apiSelect("v_channel_share_monthly", { order: "year_month", ascending: false, limit: 120 }),
            apiSelect("v_inventory_current", {
              order: ["product_name", "org_code", "product_key"],
              ascending: true,
              limit: 20000,
            }),
          ]);
        if (!cancelled) {
          setState({
            status: "ready",
            data: {
              organizations,
              connections,
              sourceSystems,
              checkpoints,
              dailyKpis,
              targetsVsActual,
              channelMonthly,
              inventory,
            },
            error: null,
          });
        }
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "Organizations") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds.from, bounds.to, liveTick]);

  const d = state.data;
  const orgs = d?.organizations || [];
  const activeOrg = useMemo(
    () => orgs.find((o) => o.org_code === selectedOrg) || orgs[0] || null,
    [orgs, selectedOrg]
  );

  const orgDetails = useMemo(() => {
    if (!d || !activeOrg) return null;
    const code = activeOrg.org_code;
    const conn = (d.connections || []).find((c) => c.org_code === code) || null;
    const sys = (d.sourceSystems || []).find((s) => s.org_code === code) || null;
    const cps = (d.checkpoints || []).filter((c) => c.org_code === code);
    const kpis = (d.dailyKpis || []).filter(
      (r) => r.org_code === code && r.full_date >= bounds.from && r.full_date <= bounds.to
    );
    const summary = summarizeDailyKpis(kpis);
    const trend = groupDailyTrend(kpis);
    const targets = (d.targetsVsActual || []).filter((t) => t.org_code === code);
    const channels = (d.channelMonthly || []).filter((c) => c.org_code === code);
    const latestChanMonth = channels.length ? [...new Set(channels.map((c) => c.year_month))].sort().pop() : null;
    const latestChannels = latestChanMonth ? channels.filter((c) => c.year_month === latestChanMonth) : [];
    const inv = (d.inventory || []).filter((i) => i.org_code === code);
    return { conn, sys, cps, summary, trend, targets, latestChanMonth, latestChannels, inv };
  }, [d, activeOrg, bounds]);

  return (
    <>
      <PageHeader
        title="Organizations"
        subtitle="Registry status, source capabilities, and per-organization performance"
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
          Slice in OLAP Explorer <ArrowRight size={15} aria-hidden="true" />
        </Link>
      </div>

      {state.status === "loading" ? <p className="muted">Loading organizations…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load organizations."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" && d ? (
        <>
          <section className="org-cards" aria-label="Organization selector">
            {orgs.map((o) => {
              const isSelected = activeOrg?.org_code === o.org_code;
              const conn = (d.connections || []).find((c) => c.org_code === o.org_code);
              return (
                <button
                  key={o.org_code}
                  type="button"
                  className={`org-card ${isSelected ? "selected" : ""}`}
                  onClick={() => setSelectedOrg(o.org_code)}
                >
                  <div className="olap-row">
                    <strong>{o.org_name}</strong>
                    <StatusBadge value={o.registry_status} />
                  </div>
                  <div className="muted small">
                    <code>{o.org_code}</code> · {o.industry || "Industry unmapped"} · {o.hq_city || "HQ unmapped"}
                  </div>
                  <div className="muted small">
                    {o.registry_status === "pending"
                      ? "Pending approval — sync disabled"
                      : `Connection: ${conn?.status || "never_synced"} · Schedule ${conn?.schedule_minutes || 60}m`}
                  </div>
                </button>
              );
            })}
          </section>

          {activeOrg && orgDetails ? (
            <>
              <section className="card">
                <div className="section-head">
                  <div>
                    <h2>
                      {activeOrg.org_name} (<code>{activeOrg.org_code}</code>)
                    </h2>
                    <p className="muted small">{activeOrg.registry_note || "Registered organization"}</p>
                  </div>
                  <StatusBadge value={activeOrg.registry_status} />
                </div>

                {activeOrg.registry_status === "pending" ? (
                  <div className="olap-warn" role="note">
                    <strong>Pending onboarding (D9):</strong> This organization is kept inactive until its source
                    mappings and organization code are approved. No connection, capabilities, or synchronization are
                    configured while pending.
                  </div>
                ) : (
                  <div className="meta-strip small muted">
                    <span>
                      Source system: <strong>{orgDetails.sys?.system_name || "–"}</strong> (contract v
                      {orgDetails.sys?.contract_version || "1.3"})
                    </span>
                    <span>
                      Last sync:{" "}
                      <strong>
                        {orgDetails.conn?.last_success_at
                          ? dateTimeLabel(orgDetails.conn.last_success_at)
                          : "Never synced"}
                      </strong>
                    </span>
                    <span>
                      Checkpoints: <strong>{orgDetails.cps.length}</strong> entities tracked
                    </span>
                  </div>
                )}
              </section>

              {activeOrg.registry_status !== "pending" ? (
                <>
                  <section className="kpis" aria-label="Organization KPIs">
                    <div className="kpi">
                      <div className="kpi-label">Net Sales ({dayLabel(bounds.from)} – {dayLabel(bounds.to)})</div>
                      <div className="kpi-value">
                        {displayMoney(orgDetails.summary.net_sales_php, { currency })}
                      </div>
                      <div className="kpi-note">
                        {countFmt(orgDetails.summary.orders)} orders · {countFmt(orgDetails.summary.units)} units
                      </div>
                    </div>
                    <div className="kpi">
                      <div className="kpi-label">Gross Profit &amp; Margin</div>
                      <div className="kpi-value">
                        {orgDetails.summary.gross_profit_php != null
                          ? displayMoney(orgDetails.summary.gross_profit_php, { currency })
                          : "Not tracked"}
                      </div>
                      <div className="kpi-note">
                        Margin {pctValue(orgDetails.summary.gross_margin_pct, 2)} · Cost coverage{" "}
                        {pctValue(orgDetails.summary.cost_coverage_pct, 1)}
                      </div>
                    </div>
                    <div className="kpi">
                      <div className="kpi-label">Discounts &amp; Refunds</div>
                      <div className="kpi-value">{displayMoney(orgDetails.summary.discount_php, { currency })}</div>
                      <div className="kpi-note">
                        Refunds {displayMoney(orgDetails.summary.refund_php, { currency })} ({countFmt(orgDetails.summary.returned_units)} units)
                      </div>
                    </div>
                    <div className="kpi">
                      <div className="kpi-label">Operating Expenses</div>
                      <div className="kpi-value">{displayMoney(orgDetails.summary.expenses_php, { currency })}</div>
                      <div className="kpi-note">
                        Operating profit{" "}
                        {orgDetails.summary.operating_profit_php != null
                          ? displayMoney(orgDetails.summary.operating_profit_php, { currency })
                          : "Not tracked"}
                      </div>
                    </div>
                  </section>

                  <section className="card">
                    <div className="section-head">
                      <h2>Daily Net Sales</h2>
                      <span className="muted small">{orgDetails.trend.length} days</span>
                    </div>
                    <OrgSparkline series={orgDetails.trend} />
                  </section>

                  <div className="two">
                    <section className="card">
                      <div className="section-head">
                        <h2>Targets vs Actual</h2>
                      </div>
                      {orgDetails.targets.length ? (
                        <div className="scroll">
                          <table>
                            <thead>
                              <tr>
                                <th>Month</th>
                                <th>Metric</th>
                                <th className="r">Target</th>
                                <th className="r">Actual</th>
                                <th className="r">Attainment</th>
                              </tr>
                            </thead>
                            <tbody>
                              {orgDetails.targets.map((t, i) => (
                                <tr key={`${t.year_month}-${t.metric}-${i}`}>
                                  <td>{monthLabel(t.year_month)}</td>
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
                                  <td className="r">{pctValue(t.attainment_pct, 1)}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>
                      ) : (
                        <p className="muted small">No monthly targets configured for {activeOrg.org_code}.</p>
                      )}
                    </section>

                    <section className="card">
                      <div className="section-head">
                        <h2>Channel Mix</h2>
                        <span className="muted small">
                          {orgDetails.latestChanMonth ? monthLabel(orgDetails.latestChanMonth) : "–"}
                        </span>
                      </div>
                      {orgDetails.latestChannels.length ? (
                        <div className="scroll">
                          <table>
                            <thead>
                              <tr>
                                <th>Channel</th>
                                <th className="r">Orders</th>
                                <th className="r">Net Sales</th>
                                <th className="r">Share</th>
                              </tr>
                            </thead>
                            <tbody>
                              {orgDetails.latestChannels.map((c) => (
                                <tr key={c.channel_type}>
                                  <td>{c.channel_type}</td>
                                  <td className="r">{countFmt(c.orders)}</td>
                                  <td className="r">{displayMoney(c.net_sales_php, { currency })}</td>
                                  <td className="r">{pctValue(c.net_sales_share_pct, 1)}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>
                      ) : (
                        <p className="muted small">No channel data available.</p>
                      )}
                    </section>
                  </div>

                  <section className="card">
                    <div className="section-head">
                      <h2>Current Inventory Snapshot</h2>
                      <span className="muted small">Latest real snapshot sent by store (D10)</span>
                    </div>
                    {orgDetails.inv.length ? (
                      <div className="scroll">
                        <table>
                          <thead>
                            <tr>
                              <th>SKU</th>
                              <th>Product</th>
                              <th>Status</th>
                              <th className="r">On Hand</th>
                              <th className="r">Reorder Level</th>
                              <th className="r">30d Sold</th>
                              <th className="r">Days Supply</th>
                              <th className="r">Replenish</th>
                            </tr>
                          </thead>
                          <tbody>
                            {orgDetails.inv.map((item) => (
                              <tr key={item.source_product_id}>
                                <td><code>{item.sku || item.source_product_id}</code></td>
                                <td>{item.product_name}</td>
                                <td><StatusBadge value={item.stock_status} /></td>
                                <td className="r">{countFmt(item.quantity_on_hand)}</td>
                                <td className="r">{item.reorder_level_missing ? "–" : countFmt(item.reorder_level)}</td>
                                <td className="r">{countFmt(item.units_sold_30d)}</td>
                                <td className="r">{item.days_of_inventory != null ? `${item.days_of_inventory}d` : "–"}</td>
                                <td className="r">{item.suggested_replenishment != null ? countFmt(item.suggested_replenishment) : "–"}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    ) : (
                      <p className="muted small">
                        No inventory snapshots sent by {activeOrg.org_code} yet (adapters return PT501 until stock
                        history grain is finalized per D10).
                      </p>
                    )}
                  </section>
                </>
              ) : null}
            </>
          ) : null}
        </>
      ) : null}
    </>
  );
}
