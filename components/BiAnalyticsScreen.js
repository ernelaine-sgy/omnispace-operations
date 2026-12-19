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
  apiRpc,
  apiSelect,
  dateBounds,
  explainApiError,
  manilaToday,
  summarizeDailyKpis,
} from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { generateDemoLines, runDemoOlap } from "../lib/olapDemo";
import { countFmt, dayLabel, displayMoney, monthLabel, pctValue } from "../lib/format";

export default function BiAnalyticsScreen() {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [currency, setCurrency] = useState("PHP");
  const [rangeKey, setRangeKey] = useState("90d");
  const [orgFilter, setOrgFilter] = useState("ALL");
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
      const olapFilters = orgFilter === "ALL" ? {} : { organization: [orgFilter] };
      const categoryReq = {
        p_dimensions: ["category", "organization"],
        p_measures: ["net_sales", "orders", "units", "gross_profit", "gross_margin_pct", "cost_coverage_pct"],
        p_mode: "group",
        p_date_from: bounds.from,
        p_date_to: bounds.to,
        p_filters: olapFilters,
        p_limit: 50,
      };
      const paymentReq = {
        p_dimensions: ["payment_method"],
        p_measures: ["net_sales", "orders", "avg_order_value"],
        p_mode: "group",
        p_date_from: bounds.from,
        p_date_to: bounds.to,
        p_filters: olapFilters,
        p_limit: 25,
      };

      if (source === "demo") {
        const demo = createDemoStore(today);
        const lines = generateDemoLines({ endDate: today, days: 365 });
        const catRes = runDemoOlap(lines, categoryReq);
        const payRes = runDemoOlap(lines, paymentReq);
        if (!cancelled) {
          setState({
            status: "ready",
            data: { ...demo, categoryRows: catRes.rows || [], paymentRows: payRes.rows || [] },
            error: null,
          });
        }
        return;
      }

      try {
        const [organizations, dailyKpis, targetsVsActual, channelMonthly, inventory, catRes, payRes] =
          await Promise.all([
            apiSelect("v_organizations", { order: "org_key", ascending: true }),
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
            apiRpc("olap", categoryReq),
            apiRpc("olap", paymentReq),
          ]);
        if (!cancelled) {
          setState({
            status: "ready",
            data: {
              organizations,
              dailyKpis,
              targetsVsActual,
              channelMonthly,
              inventory,
              categoryRows: catRes?.rows || [],
              paymentRows: payRes?.rows || [],
            },
            error: null,
          });
        }
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "BI Analytics") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds.from, bounds.to, orgFilter, liveTick]);

  const d = state.data;

  const filteredKpis = useMemo(() => {
    if (!d?.dailyKpis) return [];
    return d.dailyKpis.filter(
      (r) => r.full_date >= bounds.from && r.full_date <= bounds.to && (orgFilter === "ALL" || r.org_code === orgFilter)
    );
  }, [d, bounds, orgFilter]);

  const summary = useMemo(() => summarizeDailyKpis(filteredKpis), [filteredKpis]);

  const orgScorecard = useMemo(() => {
    if (!d?.organizations) return [];
    return d.organizations
      .filter((o) => orgFilter === "ALL" || o.org_code === orgFilter)
      .map((o) => ({
        org: o,
        kpi: summarizeDailyKpis(filteredKpis.filter((r) => r.org_code === o.org_code)),
      }));
  }, [d, filteredKpis, orgFilter]);

  const targets = useMemo(() => {
    if (!d?.targetsVsActual) return [];
    return d.targetsVsActual.filter((t) => orgFilter === "ALL" || t.org_code === orgFilter).slice(0, 18);
  }, [d, orgFilter]);

  const channelSummary = useMemo(() => {
    if (!d?.channelMonthly) return [];
    const rows = d.channelMonthly.filter((c) => orgFilter === "ALL" || c.org_code === orgFilter);
    const months = [...new Set(rows.map((r) => r.year_month))].sort();
    const latest = months[months.length - 1];
    return latest ? rows.filter((r) => r.year_month === latest) : [];
  }, [d, orgFilter]);

  const inventoryAlerts = useMemo(() => {
    if (!d?.inventory) return [];
    return d.inventory
      .filter((i) => (orgFilter === "ALL" || i.org_code === orgFilter) && i.stock_status !== "In stock")
      .slice(0, 12);
  }, [d, orgFilter]);

  return (
    <>
      <PageHeader
        title="BI Analytics"
        subtitle={`Cross-organization profitability, target attainment, channels & category performance · ${dayLabel(bounds.from)} to ${dayLabel(bounds.to)}`}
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

        <label className="olap-inline small">
          Organization
          <select value={orgFilter} onChange={(e) => setOrgFilter(e.target.value)}>
            <option value="ALL">All organizations</option>
            {(d?.organizations || []).map((o) => (
              <option key={o.org_code} value={o.org_code}>
                {o.org_name} ({o.org_code})
              </option>
            ))}
          </select>
        </label>

        <span className="olap-spacer" />
        <Link href="/olap-explorer" className="btn-link">
          Custom Slice &amp; Pivot in OLAP Explorer <ArrowRight size={15} aria-hidden="true" />
        </Link>
      </div>

      {state.status === "loading" ? <p className="muted">Loading BI analytics…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load BI analytics."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" && d ? (
        <>
          <section className="kpis" aria-label="BI Summary">
            <div className="kpi">
              <div className="kpi-label">Net Sales</div>
              <div className="kpi-value">{displayMoney(summary.net_sales_php, { currency })}</div>
              <div className="kpi-note">{countFmt(summary.orders)} completed orders</div>
            </div>
            <div className="kpi">
              <div className="kpi-label">Gross Margin (Costed Population)</div>
              <div className="kpi-value">{pctValue(summary.gross_margin_pct, 2)}</div>
              <div className="kpi-note">Cost coverage {pctValue(summary.cost_coverage_pct, 1)}</div>
            </div>
            <div className="kpi">
              <div className="kpi-label">Return Rate (Units)</div>
              <div className="kpi-value">{pctValue(summary.return_rate_pct, 2)}</div>
              <div className="kpi-note">{countFmt(summary.returned_units)} returned units</div>
            </div>
            <div className="kpi">
              <div className="kpi-label">Expense Ratio</div>
              <div className="kpi-value">
                {summary.net_sales_php > 0
                  ? pctValue((summary.expenses_php * 100) / summary.net_sales_php, 1)
                  : "–"}
              </div>
              <div className="kpi-note">{displayMoney(summary.expenses_php, { currency })} expenses</div>
            </div>
          </section>

          <section className="card">
            <div className="section-head">
              <h2>Profitability &amp; Cost Coverage Quality (Amendment A1)</h2>
              <span className="muted small">Never compare organizations without cost coverage context</span>
            </div>
            <div className="scroll">
              <table>
                <thead>
                  <tr>
                    <th>Organization</th>
                    <th>Registry</th>
                    <th className="r">Net Sales</th>
                    <th className="r">Costed Sales</th>
                    <th className="r">Cost Coverage</th>
                    <th className="r">COGS</th>
                    <th className="r">Gross Profit</th>
                    <th className="r">Gross Margin</th>
                  </tr>
                </thead>
                <tbody>
                  {orgScorecard.map(({ org, kpi }) => (
                    <tr key={org.org_code}>
                      <td>{org.org_name}</td>
                      <td><StatusBadge value={org.registry_status} /></td>
                      <td className="r">{displayMoney(kpi.net_sales_php, { currency })}</td>
                      <td className="r">{displayMoney(kpi.net_sales_costed_php, { currency })}</td>
                      <td className="r">{pctValue(kpi.cost_coverage_pct, 1)}</td>
                      <td className="r">{kpi.cogs_php != null ? displayMoney(kpi.cogs_php, { currency }) : "Not tracked"}</td>
                      <td className="r">{kpi.gross_profit_php != null ? displayMoney(kpi.gross_profit_php, { currency }) : "Not tracked"}</td>
                      <td className="r">{kpi.gross_margin_pct != null ? pctValue(kpi.gross_margin_pct, 2) : "Not tracked"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <div className="two">
            <section className="card">
              <div className="section-head">
                <h2>Category Performance</h2>
                <Link href="/olap-explorer?tab=reports" className="btn-link small">
                  Ready reports
                </Link>
              </div>
              <div className="scroll">
                <table>
                  <thead>
                    <tr>
                      <th>Category</th>
                      <th>Org</th>
                      <th className="r">Net Sales</th>
                      <th className="r">Orders</th>
                      <th className="r">Margin</th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.categoryRows.slice(0, 12).map((r, i) => (
                      <tr key={`${r.category}-${r.organization}-${i}`}>
                        <td>{r.category || "(blank)"}</td>
                        <td>{r.organization}</td>
                        <td className="r">{displayMoney(r.net_sales, { currency })}</td>
                        <td className="r">{countFmt(r.orders)}</td>
                        <td className="r">
                          {r.gross_margin_pct != null ? pctValue(r.gross_margin_pct, 2) : "Not tracked"}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>

            <section className="card">
              <div className="section-head">
                <h2>Payment Method Breakdown</h2>
              </div>
              <div className="scroll">
                <table>
                  <thead>
                    <tr>
                      <th>Payment Method</th>
                      <th className="r">Orders</th>
                      <th className="r">Net Sales</th>
                      <th className="r">AOV</th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.paymentRows.map((r, i) => (
                      <tr key={`${r.payment_method}-${i}`}>
                        <td>{r.payment_method || "(blank)"}</td>
                        <td className="r">{countFmt(r.orders)}</td>
                        <td className="r">{displayMoney(r.net_sales, { currency })}</td>
                        <td className="r">{displayMoney(r.avg_order_value, { currency, exact: true })}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          </div>

          <div className="two">
            <section className="card">
              <div className="section-head">
                <h2>Monthly Channel Share (Latest Month)</h2>
              </div>
              {channelSummary.length ? (
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Org</th>
                        <th>Month</th>
                        <th>Channel</th>
                        <th className="r">Net Sales</th>
                        <th className="r">Share</th>
                      </tr>
                    </thead>
                    <tbody>
                      {channelSummary.map((c, i) => (
                        <tr key={`${c.org_code}-${c.channel_type}-${i}`}>
                          <td>{c.org_code}</td>
                          <td>{monthLabel(c.year_month)}</td>
                          <td>{c.channel_type}</td>
                          <td className="r">{displayMoney(c.net_sales_php, { currency })}</td>
                          <td className="r">{pctValue(c.net_sales_share_pct, 1)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : (
                <p className="muted small">No channel data for the selected filter.</p>
              )}
            </section>

            <section className="card">
              <div className="section-head">
                <h2>Target Attainment &amp; Stock Alerts</h2>
              </div>
              {targets.length ? (
                <div className="scroll">
                  <table>
                    <thead>
                      <tr>
                        <th>Org</th>
                        <th>Month</th>
                        <th>Metric</th>
                        <th className="r">Attainment</th>
                      </tr>
                    </thead>
                    <tbody>
                      {targets.slice(0, 8).map((t, i) => (
                        <tr key={`${t.org_code}-${t.year_month}-${t.metric}-${i}`}>
                          <td>{t.org_code}</td>
                          <td>{monthLabel(t.year_month)}</td>
                          <td>{t.metric.replace(/_/g, " ")}</td>
                          <td className="r">{pctValue(t.attainment_pct, 1)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : (
                <p className="muted small">No targets available.</p>
              )}
              {inventoryAlerts.length ? (
                <div style={{ marginTop: 14 }}>
                  <p className="small muted">
                    <strong>Low / Out-of-stock alerts ({inventoryAlerts.length}):</strong>{" "}
                    {inventoryAlerts.map((a) => `${a.org_code} ${a.product_name} (${a.stock_status})`).join(" · ")}
                  </p>
                </div>
              ) : null}
            </section>
          </div>
        </>
      ) : null}
    </>
  );
}
