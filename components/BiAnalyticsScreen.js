"use client";

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { Banknote, ChartLine, Percent, ShoppingBag, Table2, Undo2, Wallet } from "lucide-react";
import { Breakdown, CardHead, Kpi, MetricList, PageTitle, PeriodPicker, PeriodStrip, StockStatus, TargetBars, seriesClass } from "./ui";
import BiComparisonCharts from "./BiComparisonCharts";
import { targetStatus } from "../lib/kpiMath.js";
import {
  DataSourceBar,
  DemoBanner,
  MissingSourceNotice,
} from "./DataSourceBar";
import {
  DATE_RANGES,
  apiRpc,
  apiSelect,
  apiSelectAll,
  dateBounds,
  explainApiError,
  manilaToday,
  summarizeDailyKpis,
} from "../lib/platform";
import { monthStartBack, recognizedRows, targetsAfterReturns } from "../lib/decision.js";
import { createDemoStore } from "../lib/platformDemo";
import { generateDemoLines, runDemoOlap } from "../lib/olapDemo";
import { countFmt, dayLabel, displayMoney, monthLabel, pctValue } from "../lib/format";

export default function BiAnalyticsScreen() {
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [tab, setTab] = useState("Sales");
  const [rangeKey, setRangeKey] = useState("30d"); // same default as the Executive Dashboard and Organizations
  const [customRange, setCustomRange] = useState(() => ({ from: "2021-12-01", to: today }));
  const [orgFilter, setOrgFilter] = useState("ALL");
  const [state, setState] = useState({ status: "loading", data: null, error: null });

  const bounds = useMemo(() => dateBounds(rangeKey, today, customRange.from, customRange.to), [rangeKey, today, customRange]);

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
        // The target bars show this month and last month; their actuals are counted after returns from these days.
        const [organizations, dailyKpis, targetsVsActual, channelMonthly, inventory, catRes, payRes, targetDays] =
          await Promise.all([
            apiSelect("v_organizations", { order: "org_key", ascending: true }),
            apiSelectAll("v_daily_kpis", {
              order: "full_date",
              ascending: true,
              filters: [
                { op: "gte", col: "full_date", val: bounds.from },
                { op: "lte", col: "full_date", val: bounds.to },
              ],
            }),
            apiSelect("v_target_vs_actual", { order: "target_month_key", ascending: false, limit: 120 }),
            apiSelect("v_channel_share_monthly", { order: "year_month", ascending: false, limit: 120 }),
            apiSelectAll("v_inventory_current", { order: "product_name", ascending: true }),
            apiRpc("olap", categoryReq),
            apiRpc("olap", paymentReq),
            apiSelectAll("v_daily_kpis", {
              order: "full_date",
              ascending: true,
              filters: [
                { op: "gte", col: "full_date", val: monthStartBack(today, 1) },
                { op: "lte", col: "full_date", val: today },
              ],
            }),
          ]);
        if (!cancelled) {
          setState({
            status: "ready",
            data: {
              organizations,
              dailyKpis: recognizedRows(dailyKpis).rows,
              recognized: recognizedRows(dailyKpis).recognized,
              targetsVsActual: targetsAfterReturns(targetsVsActual, targetDays, today),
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

  // Net sales targets only, the two most recent months per store (the month running now and the one before),
  // newest first: enough to see where each store stands without a long list.
  const targets = useMemo(() => {
    if (!d?.targetsVsActual) return [];
    const rows = d.targetsVsActual.filter((t) => t.metric === "net_sales" && (orgFilter === "ALL" || t.org_code === orgFilter));
    const byOrg = new Map();
    for (const t of rows.sort((a, b) => String(b.year_month).localeCompare(String(a.year_month)))) {
      const list = byOrg.get(t.org_code) || [];
      if (list.length < 2) list.push(t);
      byOrg.set(t.org_code, list);
    }
    return [...byOrg.values()].flat();
  }, [d, orgFilter]);

  // Latest month of channel shares, per store.
  const channelByStore = useMemo(() => {
    if (!d?.channelMonthly) return { month: null, stores: [] };
    const rows = d.channelMonthly.filter((c) => orgFilter === "ALL" || c.org_code === orgFilter);
    const month = [...new Set(rows.map((r) => r.year_month))].sort().pop() || null;
    const latest = rows.filter((r) => r.year_month === month);
    const stores = [...new Set(latest.map((r) => r.org_code))].sort().map((code) => ({
      code,
      parts: latest
        .filter((r) => r.org_code === code)
        .sort((x, y) => String(x.channel_type).localeCompare(String(y.channel_type)))
        .map((r) => ({ channel: r.channel_type, share: Number(r.net_sales_share_pct || 0), net: Number(r.net_sales_php || 0) })),
    }));
    return { month, stores };
  }, [d, orgFilter]);
  const channelNames = [...new Set(channelByStore.stores.flatMap((s) => s.parts.map((p) => p.channel)))].sort();

  const stock = useMemo(() => {
    const inv = (d?.inventory || []).filter((i) => orgFilter === "ALL" || i.org_code === orgFilter);
    return {
      counts: {
        in: inv.filter((i) => i.stock_status === "In stock").length,
        low: inv.filter((i) => i.stock_status === "Low stock").length,
        out: inv.filter((i) => i.stock_status === "Out of stock").length,
      },
      exceptions: inv
        .filter((i) => i.stock_status !== "In stock")
        .sort((x, y) => (x.stock_status === y.stock_status ? Number(y.units_sold_30d || 0) - Number(x.units_sold_30d || 0) : x.stock_status === "Out of stock" ? -1 : 1)),
    };
  }, [d, orgFilter]);

  // Newest sales day per store, so a running month's target shows "in progress" against the days that have data.
  const lastSalesDay = useMemo(() => {
    const out = {};
    for (const r of d?.dailyKpis || []) if (Number(r.orders || 0) > 0 && (!out[r.org_code] || r.full_date > out[r.org_code])) out[r.org_code] = r.full_date;
    return out;
  }, [d]);

  const money = (v) => displayMoney(v);
  const orgName = (code) => (d?.organizations || []).find((o) => o.org_code === code)?.org_name || code;
  const orgIndex = (code) => Math.max(0, (d?.organizations || []).findIndex((o) => o.org_code === code));
  const categoryTop = (d?.categoryRows || []).slice().sort((x, y) => Number(y.net_sales || 0) - Number(x.net_sales || 0));
  const categoryTotal = categoryTop.reduce((a, r) => a + Number(r.net_sales || 0), 0);
  const paymentTotal = (d?.paymentRows || []).reduce((a, r) => a + Number(r.net_sales || 0), 0);
  const TABS = ["Sales", "Finance", "Products", "Inventory"];

  return (
    <>
      <PageTitle
        title="BI Analytics"
        subtitle="Sales, finance, products and stock across the organizations, for the period you pick."
        actions={
          <Link href="/olap-explorer" className="btn btn-secondary">
            <Table2 size={16} aria-hidden="true" /> Open OLAP Explorer
          </Link>
        }
      />
      <PeriodStrip
        title={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)}`}
        note="Asia/Manila · complete days, today excluded · PHP"
        status={<DataSourceBar source={source} setSource={setSource} note="" />}
      >
        <label className="field">
          <span>Organization</span>
          <select value={orgFilter} onChange={(e) => setOrgFilter(e.target.value)}>
            <option value="ALL">All organizations</option>
            {(d?.organizations || []).map((o) => (
              <option key={o.org_code} value={o.org_code}>
                {o.org_name}
              </option>
            ))}
          </select>
        </label>
        <PeriodPicker
          ranges={DATE_RANGES}
          value={rangeKey}
          onChange={setRangeKey}
          customFrom={customRange.from}
          customTo={customRange.to}
          onCustomChange={(from, to) => setCustomRange({ from, to })}
        />
      </PeriodStrip>
      {source === "demo" ? <DemoBanner /> : null}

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
          <div className="kpi-grid">
            <Kpi
              label="Total sales"
              value={money(summary.gross_php)}
              note="Every completed sale at its price, before discounts and returns"
              hint="Gross sales: quantity × price. Tax and shipping are not part of it."
              icon={ShoppingBag}
            />
            <Kpi
              label="Revenue"
              value={money(summary.revenue_php)}
              note={`Net sales plus ${money(summary.shipping_php)} shipping fees charged`}
              hint="Net sales plus the shipping fees customers paid. The sales tax collected is left out, because it goes to the government."
              icon={Banknote}
              tone="teal"
            />
            <Kpi label="Net sales" value={money(summary.net_sales_php)} note={`${countFmt(summary.orders)} completed orders${d?.recognized ? " · after returns" : ""}`} icon={ChartLine} />
            <Kpi
              label="Gross margin"
              value={summary.gross_margin_pct == null ? "N/A" : pctValue(summary.gross_margin_pct, 1)}
              note={summary.cost_coverage_pct ? `On the ${pctValue(summary.cost_coverage_pct, 0)} of sales that have a cost` : "No product costs sent yet"}
              icon={Percent}
              tone="purple"
            />
            <Kpi
              label="Return rate"
              value={summary.return_rate_pct == null ? "N/A" : pctValue(summary.return_rate_pct, 1)}
              note={`${countFmt(summary.returned_units)} units returned ÷ units sold`}
              icon={Undo2}
              tone="amber"
            />
            <Kpi
              label="Expense ratio"
              value={summary.net_sales_php > 0 ? pctValue((summary.expenses_php * 100) / summary.net_sales_php, 1) : "N/A"}
              note={`${money(summary.expenses_php)} operating expenses ÷ net sales`}
              icon={Wallet}
              tone="teal"
            />
          </div>

          <div role="tablist" aria-label="Analytics view" className="tab-row">
            {TABS.map((t) => (
              <button key={t} type="button" role="tab" aria-selected={tab === t} className={`scope-button ${tab === t ? "is-selected" : ""}`} onClick={() => setTab(t)}>
                {t}
              </button>
            ))}
          </div>

          {/* The comparison charts belong to sales; on the other tabs they only repeated themselves. */}
          {tab === "Sales" ? (
            <BiComparisonCharts
              organizations={d.organizations}
              dailyKpis={d.dailyKpis}
              categoryRows={d.categoryRows}
              paymentRows={d.paymentRows}
              orgFilter={orgFilter}
              from={bounds.from}
              to={bounds.to}
            />
          ) : null}

          {tab === "Sales" ? (
            <div className="grid-2">
              <section className="card">
                <CardHead title="Payment mix" subtitle="Sales before returns, by payment method" />
                <Breakdown
                  rows={(d.paymentRows || []).slice().sort((x, y) => Number(y.net_sales || 0) - Number(x.net_sales || 0)).map((r, i) => ({
                    key: `${r.payment_method}-${i}`,
                    label: r.payment_method || "Not recorded",
                    value: Number(r.net_sales || 0),
                    display: money(r.net_sales),
                    detail: `${countFmt(r.orders)} orders · ${displayMoney(r.avg_order_value)} per order`,
                    share: paymentTotal > 0 ? Number(r.net_sales || 0) / paymentTotal : null,
                    shareOf: "sales before returns",
                  }))}
                  empty="No completed sales in this period."
                />
              </section>
              <section className="card">
                <CardHead title="Sales channels" subtitle={channelByStore.month ? `Share of each organization's sales before returns, ${monthLabel(channelByStore.month)}` : "Share of each organization's sales before returns"} />
                {channelByStore.stores.length ? (
                  <>
                    <div className="legend">
                      {channelNames.map((c, i) => (
                        <span key={c} className={seriesClass(i)}>
                          <i aria-hidden="true" />
                          {c}
                        </span>
                      ))}
                    </div>
                    <ul className="breakdown">
                      {channelByStore.stores.map((st) => (
                        <li key={st.code}>
                          <div className="breakdown-top">
                            <strong>{orgName(st.code)}</strong>
                            <span>{money(st.parts.reduce((a, p) => a + p.net, 0))}</span>
                          </div>
                          <div className="stack-bar" aria-hidden="true">
                            {st.parts.map((p) => (
                              <i key={p.channel} className={seriesClass(channelNames.indexOf(p.channel))} style={{ width: `${p.share}%` }} title={`${p.channel}: ${pctValue(p.share, 1)}`} />
                            ))}
                          </div>
                          <div className="breakdown-meta">
                            <span>{st.parts.map((p) => `${p.channel} ${pctValue(p.share, 0)}`).join(" · ")}</span>
                          </div>
                        </li>
                      ))}
                    </ul>
                  </>
                ) : (
                  <p className="muted small">No channel data for this organization.</p>
                )}
              </section>
              <section className="card">
                <CardHead title="Monthly targets" subtitle="Net sales against target for this month and last month; the line marks 100%" />
                <TargetBars
                  rows={targets.map((t, i) => ({
                    key: `${t.org_code}-${t.year_month}-${t.metric}-${i}`,
                    label: `${orgName(t.org_code)} · ${monthLabel(t.year_month)}`,
                    t,
                    status: targetStatus(t, today, lastSalesDay[t.org_code] || null),
                    money,
                  }))}
                />
              </section>
            </div>
          ) : null}

          {tab === "Finance" ? (
            <div className="grid-2">
              <section className="card">
                <CardHead title="Organization comparison" subtitle="Net sales, with gross margin and how much of the sales have a cost" />
                <Breakdown
                  rows={orgScorecard
                    .filter(({ kpi }) => kpi.net_sales_php > 0)
                    .sort((a, b) => b.kpi.net_sales_php - a.kpi.net_sales_php)
                    .map(({ org, kpi }) => ({
                      key: org.org_code,
                      label: org.org_name,
                      value: kpi.net_sales_php,
                      display: money(kpi.net_sales_php),
                      tone: seriesClass(orgIndex(org.org_code)),
                      detail:
                        kpi.gross_margin_pct != null
                          ? `Gross margin ${pctValue(kpi.gross_margin_pct, 1)} · ${pctValue(kpi.cost_coverage_pct, 0)} of sales have a cost`
                          : "No product costs sent, so no margin",
                    }))}
                  empty="No completed sales in this period."
                />
              </section>
              <section className="card">
                <CardHead title="Profit components" subtitle="For the selected organizations and period" />
                <MetricList
                  rows={[
                    ["Net sales", money(summary.net_sales_php)],
                    ["Net sales that have a cost", `${money(summary.net_sales_costed_php)} (${pctValue(summary.cost_coverage_pct, 0)})`],
                    ["Cost of goods sold", summary.cogs_php == null ? "Not sent" : money(summary.cogs_php)],
                    ["Gross profit", summary.gross_profit_php == null ? "Not sent" : money(summary.gross_profit_php)],
                    ["Operating expenses", money(summary.expenses_php)],
                    ["Operating profit", summary.operating_profit_php == null ? "Needs product costs" : money(summary.operating_profit_php)],
                    [d?.recognized ? "Refunds (already taken off net sales)" : "Refunds (not taken off net sales)", money(summary.refund_php)],
                  ]}
                />
              </section>
            </div>
          ) : null}

          {tab === "Products" ? (
            <section className="card">
              <CardHead title="Top categories" subtitle="Sales before returns by organization category, top 10; each organization keeps its own categories" action={<Link href="/olap-explorer?tab=reports" className="btn btn-ghost">Report Center</Link>} />
              <Breakdown
                rows={categoryTop.slice(0, 10).map((r, i) => ({
                  key: `${r.category}-${r.organization}-${i}`,
                  label: `${r.category || "No category"} · ${r.organization}`,
                  value: Number(r.net_sales || 0),
                  display: money(r.net_sales),
                  tone: seriesClass(orgIndex(r.organization)),
                  detail: `${countFmt(r.orders)} orders · margin ${r.gross_margin_pct != null ? pctValue(r.gross_margin_pct, 1) : "N/A"}`,
                  share: categoryTotal > 0 ? Number(r.net_sales || 0) / categoryTotal : null,
                  shareOf: "sales before returns",
                }))}
                empty="No completed sales in this period."
              />
            </section>
          ) : null}

          {tab === "Inventory" ? (
            <div className="grid-2">
              <section className="card">
                <CardHead title="Current stock status" subtitle="Latest stock snapshot from each organization, independent of the period" />
                <StockStatus counts={stock.counts} />
              </section>
              <section className="card">
                <CardHead title="Stock to act on" subtitle={`${countFmt(stock.exceptions.length)} products low or out of stock; out of stock and best sellers first`} />
                {stock.exceptions.length ? (
                  <MetricList
                    rows={stock.exceptions.slice(0, 12).map((i) => [
                      `${i.product_name} · ${orgName(i.org_code)}`,
                      `${i.stock_status}: ${countFmt(i.quantity_on_hand)} on hand${i.reorder_level_missing ? "" : `, reorder at ${countFmt(i.reorder_level)}`}`,
                    ])}
                  />
                ) : (
                  <p className="muted small">Nothing is low or out of stock.</p>
                )}
                {stock.exceptions.length > 12 ? (
                  <p className="muted small mt-3">
                    Showing 12 of {countFmt(stock.exceptions.length)}. Open an organization in{" "}
                    <Link className="table-link" href="/organizations">
                      Organizations
                    </Link>{" "}
                    for its full list.
                  </p>
                ) : null}
              </section>
            </div>
          ) : null}

        </>
      ) : null}
    </>
  );
}
