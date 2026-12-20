"use client";

import Link from "next/link";
import { useMemo } from "react";
import { ArrowRight, ShieldAlert, Target } from "lucide-react";
import { Badge, CardHead } from "./ui";
import EChartBox from "./EChartBox";
import { countFmt, displayMoney, pctValue } from "../lib/format";

function riskTone(score) {
  if (score >= 15) return { label: "High", tone: "danger" };
  if (score >= 8) return { label: "Moderate", tone: "warning" };
  return { label: "Low", tone: "success" };
}

function clamp15(n) {
  return Math.max(1, Math.min(5, Math.round(n)));
}

/**
 * Balanced Scorecard (Strategic Targets) + 5x5 Business Risk Matrix grounded in live warehouse metrics.
 */
export default function StrategyRiskPanel({ summary, targets, stock, orgLabel }) {
  const scorecard = useMemo(() => {
    const latestMonth = (targets || []).map((t) => t.year_month).sort().pop();
    const latestTargets = (targets || []).filter((t) => t.year_month === latestMonth);
    // v_target_vs_actual sends `actual` and `target_amount_php` (migration 27).
    const actualRev = latestTargets.reduce((a, t) => a + Number(t.actual || 0), 0);
    const goalRev = latestTargets.reduce((a, t) => a + Number(t.target_amount_php || 0), 0);
    const revAch = goalRev > 0 ? (actualRev / goalRev) * 100 : null;

    const netSales = Number(summary?.net_sales_php || 0);
    const grossMargin = summary?.gross_margin_pct != null ? Number(summary.gross_margin_pct) : null;
    const opMargin =
      summary?.operating_profit_php != null && netSales > 0
        ? (Number(summary.operating_profit_php) / netSales) * 100
        : null;
    const returnRate = summary?.return_rate_pct != null ? Number(summary.return_rate_pct) : null;

    const totalSkus = Number(stock?.counts?.in || 0) + Number(stock?.counts?.low || 0) + Number(stock?.counts?.out || 0);
    const inStockPct = totalSkus > 0 ? (Number(stock?.counts?.in || 0) / totalSkus) * 100 : null;

    const rows = [
      {
        id: "rev",
        perspective: "Financial",
        objective: "Monthly net sales vs. target",
        actual: goalRev > 0 ? displayMoney(actualRev) : "No targets",
        goal: goalRev > 0 ? displayMoney(goalRev) : "—",
        achievement: revAch,
        direction: "higher",
      },
      {
        id: "gm",
        perspective: "Financial",
        objective: "Gross margin %",
        actual: grossMargin == null ? "N/A" : pctValue(grossMargin, 1),
        goal: "25.0%",
        achievement: grossMargin == null ? null : (grossMargin / 25) * 100,
        direction: "higher",
      },
      {
        id: "om",
        perspective: "Financial",
        objective: "Operating margin %",
        actual: opMargin == null ? "N/A" : pctValue(opMargin, 1),
        goal: "10.0%",
        achievement: opMargin == null ? null : Math.max(0, (opMargin / 10) * 100),
        direction: "higher",
      },
      {
        id: "stock",
        perspective: "Internal Process",
        objective: "SKU in-stock availability",
        actual: inStockPct == null ? "N/A" : pctValue(inStockPct, 1),
        goal: "90.0%",
        achievement: inStockPct == null ? null : (inStockPct / 90) * 100,
        direction: "higher",
      },
      {
        id: "ret",
        perspective: "Customer",
        objective: "Product return rate (lower is better)",
        actual: returnRate == null ? "N/A" : pctValue(returnRate, 1),
        goal: "≤ 5.0%",
        achievement: returnRate == null ? null : returnRate <= 5 ? 100 : Math.max(0, (5 / returnRate) * 100),
        direction: "lower",
      },
    ];
    return { rows, revAch, grossMargin, opMargin, inStockPct, returnRate, totalSkus };
  }, [summary, targets, stock]);

  const risks = useMemo(() => {
    const outCount = Number(stock?.counts?.out || 0);
    const lowCount = Number(stock?.counts?.low || 0);
    const totalSkus = scorecard.totalSkus || 1;
    const outShare = outCount / totalSkus;
    const lowShare = lowCount / totalSkus;

    const list = [
      {
        id: "R1",
        category: "Inventory",
        title: "Stockout exposure on active SKUs",
        likelihood: outCount === 0 ? 1 : clamp15(2 + outShare * 15),
        impact: outCount === 0 ? 2 : outCount >= 10 ? 5 : 4,
        evidence: `${countFmt(outCount)} out of stock, ${countFmt(lowCount)} low stock`,
        mitigation: "Prioritize replenishment for top-selling out-of-stock items.",
      },
      {
        id: "R2",
        category: "Inventory",
        title: "Low-stock & reorder buffer pressure",
        likelihood: lowCount === 0 ? 1 : clamp15(2 + lowShare * 10),
        impact: lowCount >= 20 ? 4 : 3,
        evidence: `${countFmt(lowCount)} SKUs below reorder level`,
        mitigation: "Review supplier lead times and safety stock thresholds.",
      },
      {
        id: "R3",
        category: "Financial",
        title: "Margin compression vs. 25% benchmark",
        likelihood:
          scorecard.grossMargin == null
            ? 2
            : scorecard.grossMargin >= 25
            ? 1
            : scorecard.grossMargin >= 15
            ? 3
            : 5,
        impact: scorecard.grossMargin != null && scorecard.grossMargin < 15 ? 5 : 4,
        evidence:
          scorecard.grossMargin == null
            ? "Awaiting complete product cost coverage"
            : `Gross margin at ${pctValue(scorecard.grossMargin, 1)}`,
        mitigation: "Audit discounting, supplier costs, and negative-margin SKUs.",
      },
      {
        id: "R4",
        category: "Strategic",
        title: "Monthly net sales target shortfall",
        likelihood:
          scorecard.revAch == null ? 2 : scorecard.revAch >= 95 ? 1 : scorecard.revAch >= 80 ? 3 : 4,
        impact: 4,
        evidence:
          scorecard.revAch == null ? "No active monthly target" : `${pctValue(scorecard.revAch, 1)} of monthly target`,
        mitigation: "Reallocate promo budget and track organization pace weekly.",
      },
      {
        id: "R5",
        category: "Operational",
        title: "Customer return rate above threshold",
        likelihood:
          scorecard.returnRate == null ? 1 : scorecard.returnRate <= 3 ? 1 : scorecard.returnRate <= 5 ? 2 : 4,
        impact: 3,
        evidence:
          scorecard.returnRate == null ? "No return data" : `${pctValue(scorecard.returnRate, 1)} return rate`,
        mitigation: "Inspect top returned SKUs for quality or fulfillment issues.",
      },
    ].map((r) => {
      const score = r.likelihood * r.impact;
      return { ...r, score, ...riskTone(score) };
    });

    return list.sort((a, b) => b.score - a.score);
  }, [stock, scorecard]);

  // Build 5x5 background heatmap cells (impact x = 0..4, likelihood y = 0..4)
  const matrixData = useMemo(() => {
    const cells = [];
    for (let l = 1; l <= 5; l++) {
      for (let i = 1; i <= 5; i++) {
        const matches = risks.filter((r) => r.likelihood === l && r.impact === i);
        cells.push({
          value: [i - 1, l - 1, l * i],
          risks: matches.map((m) => m.id),
        });
      }
    }
    return cells;
  }, [risks]);

  const achSeries = scorecard.rows.filter((r) => r.achievement != null);

  return (
    <div style={{ display: "grid", gap: "var(--space-grid)" }}>
      <div className="grid-2">
        <section className="card">
          <CardHead
            title="Balanced Scorecard"
            subtitle={`${orgLabel} · the sales goal is the monthly target; the other goals are illustrative benchmarks, not targets set by the business`}
            action={<Target size={18} aria-hidden="true" className="muted" />}
          />
          <div className="table-wrap">
            <table style={{ minWidth: "30rem" }}>
              <thead>
                <tr>
                  <th>Perspective</th>
                  <th>Objective</th>
                  <th>Actual</th>
                  <th>Goal</th>
                  <th>Status</th>
                </tr>
              </thead>
              <tbody>
                {scorecard.rows.map((r) => {
                  const status =
                    r.achievement == null
                      ? { text: "Pending", tone: "neutral" }
                      : r.achievement >= 95
                      ? { text: `${r.achievement.toFixed(0)}% · On track`, tone: "success" }
                      : r.achievement >= 75
                      ? { text: `${r.achievement.toFixed(0)}% · Watch`, tone: "warning" }
                      : { text: `${r.achievement.toFixed(0)}% · At risk`, tone: "danger" };
                  return (
                    <tr key={r.id}>
                      <td>
                        <small>{r.perspective}</small>
                      </td>
                      <td>
                        <strong>{r.objective}</strong>
                      </td>
                      <td>{r.actual}</td>
                      <td>{r.goal}</td>
                      <td>
                        <Badge tone={status.tone}>{status.text}</Badge>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </section>

        <section className="card">
          <CardHead title="Goal Achievement (%)" subtitle="100% means meeting the goal; goals other than the sales target are illustrative benchmarks" />
          {achSeries.length ? (
            <EChartBox
              height={280}
              ariaLabel="Balanced Scorecard achievement bar chart"
              option={{
                tooltip: {
                  trigger: "axis",
                  axisPointer: { type: "shadow" },
                  formatter: (items) => `${items[0].name}: ${Number(items[0].value).toFixed(1)}% of goal`,
                },
                grid: { left: 12, right: 24, top: 16, bottom: 20, containLabel: true },
                xAxis: { type: "value", max: (v) => Math.max(110, Math.ceil(v.max / 10) * 10), axisLabel: { formatter: "{value}%" } },
                yAxis: {
                  type: "category",
                  inverse: true,
                  data: achSeries.map((r) => r.objective.replace(" (lower is better)", "")),
                },
                series: [
                  {
                    type: "bar",
                    barMaxWidth: 22,
                    data: achSeries.map((r) => ({
                      value: Number(Math.min(150, r.achievement).toFixed(1)),
                      itemStyle: {
                        color: r.achievement >= 95 ? "#10b981" : r.achievement >= 75 ? "#f59e0b" : "#ef4444",
                        borderRadius: [0, 4, 4, 0],
                      },
                    })),
                    markLine: {
                      silent: true,
                      symbol: "none",
                      lineStyle: { color: "#4f46e5", type: "dashed", width: 2 },
                      data: [{ xAxis: 100 }],
                    },
                  },
                ],
              }}
            />
          ) : (
            <p className="muted small">Not enough data to plot goal achievement.</p>
          )}
        </section>
      </div>

      <div className="grid-2">
        <section className="card">
          <CardHead
            title="5×5 Business Risk Matrix"
            subtitle="Likelihood (1–5) × Impact (1–5): Low 1–7, Moderate 8–14, High 15–25"
            action={<ShieldAlert size={18} aria-hidden="true" className="muted" />}
          />
          <EChartBox
            height={300}
            ariaLabel="5 by 5 Business Risk Matrix heatmap"
            option={{
              tooltip: {
                formatter: (p) => {
                  const imp = p.value[0] + 1;
                  const lik = p.value[1] + 1;
                  const score = p.value[2];
                  const ids = p.data.risks?.length ? `<br/>Risks: ${p.data.risks.join(", ")}` : "";
                  return `Likelihood ${lik} × Impact ${imp} = Score ${score}${ids}`;
                },
              },
              grid: { left: 48, right: 16, top: 16, bottom: 40 },
              xAxis: {
                type: "category",
                name: "Impact",
                nameLocation: "middle",
                nameGap: 24,
                data: ["1 · Minimal", "2 · Minor", "3 · Moderate", "4 · Major", "5 · Critical"],
              },
              yAxis: {
                type: "category",
                name: "Likelihood",
                data: ["1", "2", "3", "4", "5"],
              },
              visualMap: {
                show: false,
                min: 1,
                max: 25,
                pieces: [
                  { min: 1, max: 7, color: "#dcfce7" },
                  { min: 8, max: 14, color: "#fef3c7" },
                  { min: 15, max: 25, color: "#fee2e2" },
                ],
              },
              series: [
                {
                  type: "heatmap",
                  data: matrixData,
                  label: {
                    show: true,
                    color: "#0f172a",
                    fontWeight: 600,
                    formatter: (p) => (p.data.risks?.length ? p.data.risks.join("\n") : String(p.value[2])),
                  },
                  itemStyle: { borderColor: "#ffffff", borderWidth: 2 },
                },
              ],
            }}
          />
        </section>

        <section className="card">
          <CardHead
            title="Active Business Risk Register"
            subtitle="Scored from live operational signals; escalate high risks to Action Center"
            action={
              <Link href="/action-center" className="btn btn-ghost olap-small-btn">
                Action Center <ArrowRight size={14} aria-hidden="true" />
              </Link>
            }
          />
          <div className="table-wrap">
            <table style={{ minWidth: "30rem" }}>
              <thead>
                <tr>
                  <th>ID</th>
                  <th>Risk &amp; Evidence</th>
                  <th>L×I</th>
                  <th>Level</th>
                </tr>
              </thead>
              <tbody>
                {risks.map((r) => (
                  <tr key={r.id}>
                    <td>
                      <strong>{r.id}</strong>
                    </td>
                    <td>
                      <strong>{r.title}</strong>
                      <small>{r.evidence} · {r.mitigation}</small>
                    </td>
                    <td>
                      {r.likelihood}×{r.impact} = <strong>{r.score}</strong>
                    </td>
                    <td>
                      <Badge tone={r.tone}>{r.label}</Badge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      </div>
    </div>
  );
}
