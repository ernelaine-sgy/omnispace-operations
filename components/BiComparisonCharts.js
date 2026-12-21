"use client";

import { useMemo, useState } from "react";
import EChartBox from "./EChartBox";
import { CardHead, GrainPicker } from "./ui";
import { bucketLabel, bucketSeries, grainNoun, resolveGrain, sameYearOf } from "../lib/periods.js";
import { daysBetween } from "../lib/olap.js";
import { compact, displayMoney } from "../lib/format";
import { comparisonPanels, shortDay } from "../lib/executive.js";
import { financialDailyRow } from "../lib/finance.js";


// Top 7 slices plus "Other", so every percentage is a share of ALL net sales, not of the slices shown.
function withOther(list) {
  const sorted = list.filter((x) => x.value > 0).sort((a, b) => b.value - a.value);
  if (sorted.length <= 8) return sorted;
  const rest = sorted.slice(7).reduce((a, x) => a + x.value, 0);
  return [...sorted.slice(0, 7), { name: "Other", value: Number(rest.toFixed(2)) }];
}


const TREND_METRICS = [
  { key: "gross_php", label: "Total sales", money: true },
  { key: "revenue_php", label: "Total revenue", money: true },
  { key: "net_sales_php", label: "Net sales", money: true },
  { key: "gross_profit_php", label: "Gross profit", money: true },
  { key: "refund_php", label: "Refunds", money: true },
  { key: "expenses_php", label: "Expenses", money: true },
  { key: "orders", label: "Orders", money: false },
];

// Total revenue per day (net sales plus other operating revenue), with refunds and expenses left empty for an
// organization that does not send them (lib/finance.js financialDailyRow).
const withRevenue = (rows) => rows.map((r) => financialDailyRow(r));

// Trend layout (Dec 2026, the user's call): every organization on one chart so they can be compared directly.
// Lines are straight (a smoothed curve dips below the real values), each organization keeps its colour on every
// chart, and days after an organization's newest synced day are left as a gap, never drawn as zero; the chart
// says under it which organizations stop early.
export default function BiComparisonCharts({ organizations = [], dailyKpis = [], categoryRows = [], paymentRows = [], orgFilter = "ALL", from = null, to = null }) {
  const [compareMode, setCompareMode] = useState("trend"); // trend | grouped
  const [trendMetric, setTrendMetric] = useState("gross_php");
  const [shareBy, setShareBy] = useState("category"); // category | payment | store
  // Day, week, month, quarter or year; "auto" picks from the period's length (lib/periods.js).
  const [grainChoice, setGrainChoice] = useState("auto");
  const spanDays = from && to ? daysBetween(from, to) + 1 : 30;
  const grain = resolveGrain(grainChoice, spanDays);
  const unit = grainNoun(grain);

  const orgMap = useMemo(() => {
    const m = {};
    for (const o of organizations) m[o.org_code] = o.org_name;
    return m;
  }, [organizations]);
  // An organization's place in the organization order sets its colour, the same as seriesClass on the other charts.
  const orgIndex = useMemo(() => {
    const m = {};
    organizations.forEach((o, i) => (m[o.org_code] = i));
    return (code) => (code in m ? m[code] : organizations.length);
  }, [organizations]);

  const storeTotals = useMemo(() => {
    const byOrg = {};
    for (const r of dailyKpis) {
      if (orgFilter !== "ALL" && r.org_code !== orgFilter) continue;
      const cur = (byOrg[r.org_code] ||= { code: r.org_code, gross: 0, net: 0, ship: 0, profit: 0, hasCost: false, refund: 0, exp: 0 });
      cur.gross += Number(r.gross_php || 0);
      cur.net += Number(r.net_sales_php || 0);
      cur.ship += Number(r.shipping_php || 0);
      if (r.gross_profit_php != null) cur.hasCost = true;
      cur.profit += Number(r.gross_profit_php || 0);
      cur.refund += Number(r.refund_php || 0);
      cur.exp += Number(r.expenses_php || 0);
    }
    return Object.values(byOrg).sort((a, b) => b.net - a.net);
  }, [dailyKpis, orgFilter]);

  const compareOption = useMemo(() => {
    if (!storeTotals.length) return null;
    if (compareMode === "trend") {
      const metric = TREND_METRICS.find((m) => m.key === trendMetric) || TREND_METRICS[0];
      const known = [...new Set(dailyKpis.map((r) => r.full_date))].sort();
      const start = from || known[0];
      const end = to || known[known.length - 1];
      if (!start || !end) return null;
      const codes = storeTotals.map((s) => s.code).sort((a, b) => orgIndex(a) - orgIndex(b));
      const daily = comparisonPanels(withRevenue(dailyKpis), codes, start, end, metric.key);
      const { dates, series: panels } = bucketSeries({ dates: daily.dates, series: daily.panels }, grain);
      const sameYear = sameYearOf(dates);
      const labels = dates.map((k) => bucketLabel(k, grain, sameYear));
      return {
        tooltip: {
          trigger: "axis",
          valueFormatter: (v) => (v == null ? "No data synced" : metric.money ? displayMoney(v, { exact: true }) : Number(v).toLocaleString("en-PH")),
        },
        legend: { top: 0, type: "scroll", icon: "roundRect", itemWidth: 14, itemHeight: 4 },
        grid: { left: 8, right: 16, top: 40, bottom: 8, containLabel: true },
        xAxis: { type: "category", boundaryGap: false, data: labels, axisLabel: { hideOverlap: true } },
        yAxis: { type: "value", splitNumber: 4, axisLabel: { formatter: (v) => (metric.money ? `₱${compact(v)}` : compact(v)) } },
        series: panels.map((p) => ({
          name: orgMap[p.org_code] || p.org_code,
          type: "line",
          smooth: false,
          colorIndex: orgIndex(p.org_code),
          showSymbol: dates.length <= 40,
          symbolSize: 5,
          lineStyle: { width: 2 },
          connectNulls: false,
          emphasis: { focus: "series" },
          data: p.points,
        })),
      };
    }

    return {
      tooltip: { trigger: "axis", axisPointer: { type: "shadow" }, valueFormatter: (v) => (v == null ? "No product costs sent" : displayMoney(v, { exact: true })) },
      legend: { top: 0 },
      grid: { left: 56, right: 16, top: 36, bottom: 28 },
      xAxis: { type: "category", data: storeTotals.map((s) => orgMap[s.code] || s.code) },
      yAxis: { type: "value", axisLabel: { formatter: (v) => `₱${compact(v)}` } },
      series: [
        { name: "Total sales", type: "bar", data: storeTotals.map((s) => Number(s.gross.toFixed(2))) },
        { name: "Revenue", type: "bar", data: storeTotals.map((s) => Number((s.net + s.ship).toFixed(2))) },
        { name: "Net sales", type: "bar", data: storeTotals.map((s) => Number(s.net.toFixed(2))) },
        // A store that sends no product costs has no gross profit: no bar, not a ₱0 bar.
        { name: "Gross profit", type: "bar", data: storeTotals.map((s) => (s.hasCost ? Number(s.profit.toFixed(2)) : null)) },
        { name: "Refunds", type: "bar", data: storeTotals.map((s) => Number(s.refund.toFixed(2))) },
        { name: "Expenses", type: "bar", data: storeTotals.map((s) => Number(s.exp.toFixed(2))) },
      ],
    };
  }, [storeTotals, compareMode, trendMetric, dailyKpis, orgMap, orgIndex, from, to, grain]);

  // Organizations whose synced data stops before the end of the period, said in words under the trend.
  const trendNote = useMemo(() => {
    if (compareMode !== "trend" || !storeTotals.length) return [];
    const known = [...new Set(dailyKpis.map((r) => r.full_date))].sort();
    const start = from || known[0];
    const end = to || known[known.length - 1];
    if (!start || !end) return [];
    return comparisonPanels(dailyKpis, storeTotals.map((s) => s.code), start, end, "orders")
      .panels.filter((p) => p.empty || p.through)
      .sort((a, b) => orgIndex(a.org_code) - orgIndex(b.org_code))
      .map((p) => `${orgMap[p.org_code] || p.org_code}: ${p.empty ? "no data synced in this period" : `no data synced after ${shortDay(p.through)}`}`);
  }, [compareMode, storeTotals, dailyKpis, from, to, orgMap, orgIndex]);

  const shareOption = useMemo(() => {
    let items = [];
    if (shareBy === "category") {
      const grouped = {};
      for (const r of categoryRows) {
        const k = r.category || "(Uncategorized)";
        grouped[k] = (grouped[k] || 0) + Number(r.net_sales || 0);
      }
      items = withOther(Object.entries(grouped).map(([name, value]) => ({ name, value: Math.max(0, Number(value.toFixed(2))) })));
    } else if (shareBy === "payment") {
      items = withOther(paymentRows.map((r) => ({ name: r.payment_method || "Not recorded", value: Math.max(0, Number(r.net_sales || 0)) })));
    } else {
      items = storeTotals.map((s) => ({ name: orgMap[s.code] || s.code, value: Math.max(0, Number(s.net.toFixed(2))), colorIndex: orgIndex(s.code) }));
    }
    if (!items.length) return null;
    return {
      tooltip: {
        trigger: "item",
        formatter: (p) => `${p.name}: ${displayMoney(p.value, { exact: true })} (${p.percent}%)`,
      },
      legend: { top: 0, type: "scroll" },
      series: [
        {
          name: "Share of sales",
          type: "pie",
          radius: ["44%", "74%"],
          center: ["50%", "57%"],
          itemStyle: { borderRadius: 4, borderWidth: 2 },
          label: { formatter: "{b}: {d}%" },
          data: items,
        },
      ],
    };
  }, [shareBy, categoryRows, paymentRows, storeTotals, orgMap, orgIndex]);

  if (!compareOption && !shareOption) return null;

  return (
    <div className="grid-2 mb-4" style={{ alignItems: "start" }}>
      <section className="card">
        <CardHead
          title="Organization comparison"
          subtitle={
            compareMode === "trend"
              ? `${TREND_METRICS.find((m) => m.key === trendMetric)?.label || "Net sales"} per organization, by ${unit}`
              : "Total sales, revenue, net sales, gross profit, refunds and expenses per organization for the period"
          }
          action={
            <div className="olap-row" style={{ gap: "6px", flexWrap: "wrap" }}>
              {compareMode === "trend" ? <GrainPicker value={grainChoice} onChange={setGrainChoice} resolved={grain} /> : null}
              {compareMode === "trend" ? (
                <select aria-label="Trend metric" value={trendMetric} onChange={(e) => setTrendMetric(e.target.value)} style={{ minWidth: "120px" }}>
                  {TREND_METRICS.map((m) => (
                    <option key={m.key} value={m.key}>{m.label}</option>
                  ))}
                </select>
              ) : null}
              <button type="button" className={compareMode === "trend" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setCompareMode("trend")}>
                Trend line
              </button>
              <button type="button" className={compareMode === "grouped" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setCompareMode("grouped")}>
                Grouped bars
              </button>
            </div>
          }
        />
        {compareOption ? (
          <>
            <EChartBox option={compareOption} height={320} ariaLabel="Organization comparison chart" />
            {trendNote.length ? <p className="fine-print" style={{ margin: ".5rem 0 0" }}>{trendNote.join(" · ")}. The line stops there instead of dropping to zero.</p> : null}
          </>
        ) : (
          <p className="muted small">No data in range.</p>
        )}
      </section>

      <section className="card">
        <CardHead
          title="Share of sales"
          subtitle={shareBy === "category" ? "Sales before returns by category name, all organizations together; top 7 and Other" : shareBy === "payment" ? "Sales before returns by payment method; top 7 and Other" : "Net sales by organization"}
          action={
            <div className="olap-row" style={{ gap: "4px" }}>
              <button type="button" className={shareBy === "category" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setShareBy("category")}>
                Category
              </button>
              <button type="button" className={shareBy === "payment" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setShareBy("payment")}>
                Payment
              </button>
              <button type="button" className={shareBy === "store" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setShareBy("store")}>
                Organization
              </button>
            </div>
          }
        />
        {shareOption ? <EChartBox option={shareOption} height={300} ariaLabel="Net sales share donut chart" /> : <p className="muted small">No data in range.</p>}
      </section>
    </div>
  );
}
