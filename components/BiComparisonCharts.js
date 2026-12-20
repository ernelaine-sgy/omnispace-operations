"use client";

import { useMemo, useState } from "react";
import EChartBox from "./EChartBox";
import { CardHead } from "./ui";
import { compact, displayMoney } from "../lib/format";


// Top 7 slices plus "Other", so every percentage is a share of ALL net sales, not of the slices shown.
function withOther(list) {
  const sorted = list.filter((x) => x.value > 0).sort((a, b) => b.value - a.value);
  if (sorted.length <= 8) return sorted;
  const rest = sorted.slice(7).reduce((a, x) => a + x.value, 0);
  return [...sorted.slice(0, 7), { name: "Other", value: Number(rest.toFixed(2)) }];
}


const TREND_METRICS = [
  { key: "net_sales_php", label: "Net sales", money: true },
  { key: "gross_profit_php", label: "Gross profit", money: true },
  { key: "refund_php", label: "Refunds", money: true },
  { key: "expenses_php", label: "Expenses", money: true },
  { key: "orders", label: "Orders", money: false },
];

export default function BiComparisonCharts({ organizations = [], dailyKpis = [], categoryRows = [], paymentRows = [], orgFilter = "ALL" }) {
  const [compareMode, setCompareMode] = useState("trend"); // trend | grouped
  const [trendMetric, setTrendMetric] = useState("net_sales_php");
  const [shareBy, setShareBy] = useState("category"); // category | payment | store

  const orgMap = useMemo(() => {
    const m = {};
    for (const o of organizations) m[o.org_code] = o.org_name;
    return m;
  }, [organizations]);

  const storeTotals = useMemo(() => {
    const byOrg = {};
    for (const r of dailyKpis) {
      if (orgFilter !== "ALL" && r.org_code !== orgFilter) continue;
      const cur = (byOrg[r.org_code] ||= { code: r.org_code, net: 0, profit: 0, hasCost: false, refund: 0, exp: 0 });
      cur.net += Number(r.net_sales_php || 0);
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
      const dates = [...new Set(dailyKpis.map((r) => r.full_date))].sort();
      const codes = storeTotals.map((s) => s.code);
      const lookup = {};
      for (const r of dailyKpis) {
        const raw = r[metric.key];
        lookup[`${r.org_code}|${r.full_date}`] = raw == null ? null : Number(raw);
      }
      return {
        tooltip: {
          trigger: "axis",
          valueFormatter: (v) => (v == null ? "–" : metric.money ? displayMoney(v, { exact: true }) : Number(v).toLocaleString("en-PH")),
        },
        legend: { top: 0, type: "scroll" },
        grid: { left: 56, right: 16, top: 36, bottom: 28 },
        xAxis: { type: "category", boundaryGap: false, data: dates.map((d) => d.slice(5)) },
        yAxis: { type: "value", axisLabel: { formatter: (v) => (metric.money ? `₱${compact(v)}` : compact(v)) } },
        series: codes.map((code) => ({
          name: orgMap[code] || code,
          type: "line",
          smooth: 0.25,
          showSymbol: false,
          data: dates.map((dt) => lookup[`${code}|${dt}`] ?? null),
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
        { name: "Net sales", type: "bar", data: storeTotals.map((s) => Number(s.net.toFixed(2))) },
        // A store that sends no product costs has no gross profit: no bar, not a ₱0 bar.
        { name: "Gross profit", type: "bar", data: storeTotals.map((s) => (s.hasCost ? Number(s.profit.toFixed(2)) : null)) },
        { name: "Refunds", type: "bar", data: storeTotals.map((s) => Number(s.refund.toFixed(2))) },
        { name: "Expenses", type: "bar", data: storeTotals.map((s) => Number(s.exp.toFixed(2))) },
      ],
    };
  }, [storeTotals, compareMode, trendMetric, dailyKpis, orgMap]);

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
      items = storeTotals.map((s) => ({ name: orgMap[s.code] || s.code, value: Math.max(0, Number(s.net.toFixed(2))) }));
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
  }, [shareBy, categoryRows, paymentRows, storeTotals, orgMap]);

  if (!compareOption && !shareOption) return null;

  return (
    <div className="grid-2 mb-4" style={{ alignItems: "start" }}>
      <section className="card">
        <CardHead
          title="Organization comparison"
          subtitle={
            compareMode === "trend"
              ? `Daily ${(TREND_METRICS.find((m) => m.key === trendMetric)?.label || "Net sales").toLowerCase()} per organization`
              : "Net sales, gross profit, refunds and expenses per organization for the period"
          }
          action={
            <div className="olap-row" style={{ gap: "6px", flexWrap: "wrap" }}>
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
        {compareOption ? <EChartBox option={compareOption} height={300} ariaLabel="Organization comparison chart" /> : <p className="muted small">No data in range.</p>}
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
