"use client";

import { useMemo, useState } from "react";
import { RotateCcw, SlidersHorizontal } from "lucide-react";
import { Badge, CardHead, MetricList } from "./ui";
import EChartBox from "./EChartBox";
import { displayMoney, pctValue } from "../lib/format";

const PRESETS = [
  { label: "Reset (0% / 0%)", rev: 0, cogs: 0, opex: 0 },
  { label: "Conservative (-5% / +2%)", rev: -5, cogs: 2, opex: 0 },
  { label: "Base Growth (+10% / +3%)", rev: 10, cogs: 3, opex: 0 },
  { label: "Upside (+20% / +5%)", rev: 20, cogs: 5, opex: 2 },
];

/**
 * Interactive What-If Scenario Calculator grounded in the selected period's actual financial baseline.
 */
export default function WhatIfScenarioPanel({ summary, orgLabel }) {
  // Opens at 0% / 0% / 0%, so the first numbers shown are the actual baseline, not a projection.
  const [revChange, setRevChange] = useState(0);
  const [cogsChange, setCogsChange] = useState(0);
  const [opexChange, setOpexChange] = useState(0);

  const baseRevenue = Number(summary?.net_sales_php || 0);
  const hasCogs = summary?.cogs_php != null;
  // Product costs exist only for part of the sales (cost coverage). Sales with no cost are given the same cost share
  // as the costed sales, matching the gross margin shown on the dashboards, instead of counting them as 100% margin.
  const costedSales = Number(summary?.net_sales_costed_php || 0);
  const coverage = baseRevenue > 0 ? costedSales / baseRevenue : 0;
  const baseCogs = coverage > 0 ? Number(summary?.cogs_php || 0) / coverage : 0;
  const baseOpex = Number(summary?.expenses_php || 0);
  const baseGrossProfit = baseRevenue - baseCogs;
  const baseOpProfit = baseGrossProfit - baseOpex;
  const baseOpMargin = baseRevenue > 0 ? (baseOpProfit / baseRevenue) * 100 : null;

  const projected = useMemo(() => {
    const revenue = baseRevenue * (1 + revChange / 100);
    const cogs = baseCogs * (1 + cogsChange / 100);
    const opex = baseOpex * (1 + opexChange / 100);
    const grossProfit = revenue - cogs;
    const opProfit = grossProfit - opex;
    const opMargin = revenue > 0 ? (opProfit / revenue) * 100 : null;
    const grossMargin = revenue > 0 ? (grossProfit / revenue) * 100 : null;
    const profitDelta = opProfit - baseOpProfit;
    const profitChangePct = baseOpProfit !== 0 ? (profitDelta / Math.abs(baseOpProfit)) * 100 : null;
    return { revenue, cogs, opex, grossProfit, opProfit, opMargin, grossMargin, profitDelta, profitChangePct };
  }, [baseRevenue, baseCogs, baseOpex, baseOpProfit, revChange, cogsChange, opexChange]);

  const money = (v) => displayMoney(v);
  const signedPct = (v) => (v == null ? "N/A" : `${v >= 0 ? "+" : ""}${v.toFixed(1)}%`);

  if (baseRevenue <= 0 || !hasCogs || coverage <= 0) {
    return (
      <section className="card">
        <CardHead title="What-If Scenario Calculator" subtitle={`Financial sensitivity model · ${orgLabel}`} />
        <p className="muted small">
          {baseRevenue <= 0
            ? "No completed sales in the selected period to model."
            : "Product cost (COGS) data is required before running margin and profit scenarios."}
        </p>
      </section>
    );
  }

  return (
    <div className="grid-2">
      <section className="card">
        <CardHead
          title="What-If Scenario Calculator"
          subtitle={`Test net sales and cost assumptions against ${orgLabel} baseline. ${(coverage * 100).toFixed(0)}% of sales have a product cost; the rest are costed at the same rate.`}
          action={
            <button
              type="button"
              className="btn btn-ghost olap-small-btn"
              onClick={() => {
                setRevChange(0);
                setCogsChange(0);
                setOpexChange(0);
              }}
            >
              <RotateCcw size={14} aria-hidden="true" /> Reset
            </button>
          }
        />

        <div className="olap-row" style={{ flexWrap: "wrap", gap: "6px", marginBottom: "1rem" }}>
          {PRESETS.map((p) => {
            const active = revChange === p.rev && cogsChange === p.cogs && opexChange === p.opex;
            return (
              <button
                key={p.label}
                type="button"
                className={active ? "olap-small-btn" : "ghost olap-small-btn"}
                onClick={() => {
                  setRevChange(p.rev);
                  setCogsChange(p.cogs);
                  setOpexChange(p.opex);
                }}
              >
                {p.label}
              </button>
            );
          })}
        </div>

        <div style={{ display: "grid", gap: "1rem" }}>
          <label style={{ display: "grid", gap: "0.35rem" }}>
            <div style={{ display: "flex", justifyContent: "space-between", fontSize: "0.875rem" }}>
              <span>
                <SlidersHorizontal size={13} aria-hidden="true" style={{ verticalAlign: "text-bottom", marginRight: "4px" }} />
                Net sales change
              </span>
              <strong>{signedPct(revChange)}</strong>
            </div>
            <input
              type="range"
              min={-20}
              max={30}
              step={1}
              value={revChange}
              onChange={(e) => setRevChange(Number(e.target.value))}
              aria-label="Net sales change percentage"
            />
          </label>

          <label style={{ display: "grid", gap: "0.35rem" }}>
            <div style={{ display: "flex", justifyContent: "space-between", fontSize: "0.875rem" }}>
              <span>COGS change</span>
              <strong>{signedPct(cogsChange)}</strong>
            </div>
            <input
              type="range"
              min={-10}
              max={25}
              step={1}
              value={cogsChange}
              onChange={(e) => setCogsChange(Number(e.target.value))}
              aria-label="COGS change percentage"
            />
          </label>

          <label style={{ display: "grid", gap: "0.35rem" }}>
            <div style={{ display: "flex", justifyContent: "space-between", fontSize: "0.875rem" }}>
              <span>Operating expenses change</span>
              <strong>{signedPct(opexChange)}</strong>
            </div>
            <input
              type="range"
              min={-15}
              max={20}
              step={1}
              value={opexChange}
              onChange={(e) => setOpexChange(Number(e.target.value))}
              aria-label="Operating expenses change percentage"
            />
          </label>
        </div>

        <div className="mt-3" style={{ paddingTop: "0.75rem", borderTop: "1px solid var(--line)" }}>
          <MetricList
            rows={[
              ["Projected net sales", `${money(projected.revenue)} (baseline ${money(baseRevenue)})`],
              ["Projected COGS", `${money(projected.cogs)} (baseline ${money(baseCogs)})`],
              ["Projected gross profit", `${money(projected.grossProfit)} (${pctValue(projected.grossMargin, 1)})`],
              ["Projected operating expenses", `${money(projected.opex)} (baseline ${money(baseOpex)})`],
              [
                "Projected operating profit",
                <span key="op" style={{ display: "inline-flex", alignItems: "center", gap: "8px" }}>
                  <strong>{money(projected.opProfit)}</strong>
                  <Badge tone={projected.profitDelta >= 0 ? "success" : "danger"}>
                    {projected.profitChangePct == null ? "N/A" : signedPct(projected.profitChangePct)}
                  </Badge>
                </span>,
              ],
              [
                "Projected operating margin",
                `${pctValue(projected.opMargin, 1)} (baseline ${baseOpMargin == null ? "N/A" : pctValue(baseOpMargin, 1)})`,
              ],
            ]}
          />
        </div>
        <p className="fine-print mt-2">
          Illustrative scenario model based on current period totals ({pctValue(summary.cost_coverage_pct, 0)} cost coverage) — not a statistical forecast.
        </p>
      </section>

      <section className="card">
        <CardHead title="Baseline vs. Projected" subtitle="Side-by-side financial impact (PHP)" />
        <EChartBox
          height={340}
          ariaLabel="Baseline vs Projected financial comparison chart"
          option={{
            color: ["#94a3b8", "#4f46e5"],
            tooltip: {
              trigger: "axis",
              axisPointer: { type: "shadow" },
              formatter: (items) =>
                items.map((it) => `${it.seriesName} · ${it.name}: ${displayMoney(it.value, { exact: true })}`).join("<br/>"),
            },
            legend: { top: 0 },
            grid: { left: 16, right: 16, top: 40, bottom: 24, containLabel: true },
            xAxis: { type: "category", data: ["Net sales", "COGS", "Gross profit", "Operating profit"] },
            yAxis: {
              type: "value",
              axisLabel: { formatter: (v) => displayMoney(v) },
            },
            series: [
              {
                name: "Baseline",
                type: "bar",
                barMaxWidth: 32,
                data: [baseRevenue, baseCogs, baseGrossProfit, baseOpProfit],
              },
              {
                name: "Projected",
                type: "bar",
                barMaxWidth: 32,
                data: [projected.revenue, projected.cogs, projected.grossProfit, projected.opProfit],
              },
            ],
          }}
        />
      </section>
    </div>
  );
}
