"use client";

import { useMemo, useState } from "react";
import EChartBox from "./EChartBox";
import { CardHead } from "./ui";
import { compact, displayMoney } from "../lib/format";

const PALETTE = ["#6366f1", "#0ea5e9", "#10b981", "#f59e0b", "#ec4899", "#8b5cf6", "#14b8a6"];

export default function BiComparisonCharts({ organizations = [], dailyKpis = [], categoryRows = [], paymentRows = [], orgFilter = "ALL" }) {
  const [compareMode, setCompareMode] = useState("grouped"); // grouped | trend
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
      const cur = (byOrg[r.org_code] ||= { code: r.org_code, net: 0, profit: 0, refund: 0, exp: 0 });
      cur.net += Number(r.net_sales_php || 0);
      cur.profit += Number(r.gross_profit_php || 0);
      cur.refund += Number(r.refund_php || 0);
      cur.exp += Number(r.expenses_php || 0);
    }
    return Object.values(byOrg).sort((a, b) => b.net - a.net);
  }, [dailyKpis, orgFilter]);

  const compareOption = useMemo(() => {
    if (!storeTotals.length) return null;
    if (compareMode === "trend") {
      const dates = [...new Set(dailyKpis.map((r) => r.full_date))].sort();
      const codes = storeTotals.map((s) => s.code);
      const lookup = {};
      for (const r of dailyKpis) {
        lookup[`${r.org_code}|${r.full_date}`] = Number(r.net_sales_php || 0);
      }
      return {
        color: PALETTE,
        tooltip: { trigger: "axis", valueFormatter: (v) => displayMoney(v, { exact: true }) },
        legend: { top: 0, type: "scroll" },
        grid: { left: 56, right: 16, top: 36, bottom: 28 },
        xAxis: { type: "category", boundaryGap: false, data: dates.map((d) => d.slice(5)) },
        yAxis: { type: "value", axisLabel: { formatter: (v) => `₱${compact(v)}` } },
        series: codes.map((code) => ({
          name: orgMap[code] || code,
          type: "line",
          smooth: 0.25,
          showSymbol: false,
          data: dates.map((dt) => lookup[`${code}|${dt}`] ?? 0),
        })),
      };
    }

    return {
      color: PALETTE,
      tooltip: { trigger: "axis", axisPointer: { type: "shadow" }, valueFormatter: (v) => displayMoney(v, { exact: true }) },
      legend: { top: 0 },
      grid: { left: 56, right: 16, top: 36, bottom: 28 },
      xAxis: { type: "category", data: storeTotals.map((s) => orgMap[s.code] || s.code) },
      yAxis: { type: "value", axisLabel: { formatter: (v) => `₱${compact(v)}` } },
      series: [
        { name: "Net Sales", type: "bar", data: storeTotals.map((s) => Number(s.net.toFixed(2))) },
        { name: "Gross Profit", type: "bar", data: storeTotals.map((s) => Number(s.profit.toFixed(2))) },
        { name: "Refunds", type: "bar", data: storeTotals.map((s) => Number(s.refund.toFixed(2))) },
        { name: "Expenses", type: "bar", data: storeTotals.map((s) => Number(s.exp.toFixed(2))) },
      ],
    };
  }, [storeTotals, compareMode, dailyKpis, orgMap]);

  const shareOption = useMemo(() => {
    let items = [];
    if (shareBy === "category") {
      const grouped = {};
      for (const r of categoryRows) {
        const k = r.category || "(Uncategorized)";
        grouped[k] = (grouped[k] || 0) + Number(r.net_sales || 0);
      }
      items = Object.entries(grouped)
        .map(([name, value]) => ({ name, value: Math.max(0, Number(value.toFixed(2))) }))
        .sort((a, b) => b.value - a.value)
        .slice(0, 8);
    } else if (shareBy === "payment") {
      items = paymentRows
        .map((r) => ({ name: r.payment_method || "Not recorded", value: Math.max(0, Number(r.net_sales || 0)) }))
        .sort((a, b) => b.value - a.value)
        .slice(0, 8);
    } else {
      items = storeTotals.map((s) => ({ name: orgMap[s.code] || s.code, value: Math.max(0, Number(s.net.toFixed(2))) }));
    }
    if (!items.length) return null;
    return {
      color: PALETTE,
      tooltip: {
        trigger: "item",
        formatter: (p) => `${p.name}: ${displayMoney(p.value, { exact: true })} (${p.percent}%)`,
      },
      legend: { top: 0, type: "scroll" },
      series: [
        {
          name: "Net Sales Share",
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
          title="Organization & Metric Comparison"
          subtitle="Compare organizations and financial measures side-by-side"
          action={
            <div className="olap-row" style={{ gap: "4px" }}>
              <button type="button" className={compareMode === "grouped" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setCompareMode("grouped")}>
                Grouped Bars
              </button>
              <button type="button" className={compareMode === "trend" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setCompareMode("trend")}>
                Trend Line
              </button>
            </div>
          }
        />
        {compareOption ? <EChartBox option={compareOption} height={300} ariaLabel="Organization comparison chart" /> : <p className="muted small">No data in range.</p>}
      </section>

      <section className="card">
        <CardHead
          title="Net Sales Share (Donut)"
          subtitle="Part-to-whole breakdown across categories, payments, or organizations"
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
