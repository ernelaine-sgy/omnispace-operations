"use client";

import { useMemo, useState } from "react";
import EChartBox from "../EChartBox";
import { cellText, dimLabel, formatMeasure, isSubtotalRow, measureInfo, measureLabel } from "../../lib/olap";

// Chart for the OLAP Explorer (detail and pivot views), drawn with Apache ECharts.
// Rules (QA review, Dec 2026):
// - One unit per chart: only measures in the same unit as the first one are drawn together, so orders are never
//   drawn on a peso axis. The rest stay in the table.
// - When the rows run over time (one time dimension, plus at most one other), it is a line per value of the other
//   dimension with every period shown, instead of a bar per row cut at 24 rows.
// - Stacked bars and donuts only for measures that add up (money and counts), never for a percentage or an average,
//   and never with the pivot's Total column in the stack.
// - Lines are straight: a smoothed curve dips below or above the real values between points.

const TIME_DIMS = ["year", "quarter", "month", "day"];
const MAX_LINES = 8;

const additive = (m) => measureInfo(m).format !== "pct" && m !== "avg_order_value";
const sameUnit = (a, b) => measureInfo(a).format === measureInfo(b).format && additive(a) === additive(b);
const fmt = (m) => (v) => formatMeasure(m, v, { compact: false });
const fmtAxis = (m) => (v) => formatMeasure(m, v, { compact: true });

function pivotRowLabel(r) {
  return r.labels.map((l) => (l.kind === "blank" ? "(blank)" : String(l.value))).join(" · ");
}

export default function BarChart({ series, measure, data, dims = [], mode = "group", measures = [], pivot = null }) {
  const [chosen, setChosen] = useState(null); // null = the default for the data shape

  const shape = useMemo(() => {
    const first = pivot ? pivot.measure || measure : measures[0] || measure;
    const drawn = pivot ? [first] : (measures.length ? measures : [measure]).filter((m) => sameUnit(m, first)).slice(0, 4);
    const timeDims = dims.filter((d) => TIME_DIMS.includes(d));
    const overTime = !pivot && timeDims.length === 1 && dims.length <= 2;
    const types = [
      { key: "bar", label: "Bar" },
      ...(additive(first) && (pivot || drawn.length > 1 || overTime) ? [{ key: "stacked", label: "Stacked bar" }] : []),
      { key: "line", label: "Line" },
      ...(additive(first) && !overTime && !pivot ? [{ key: "pie", label: "Donut" }] : []),
    ];
    return { first, drawn, overTime, timeDim: timeDims[0] || null, otherDim: dims.find((d) => !TIME_DIMS.includes(d)) || null, types };
  }, [pivot, measure, measures, dims]);

  const defaultType = shape.overTime ? "line" : "bar";
  const chartType = shape.types.some((t) => t.key === chosen) ? chosen : defaultType;

  const option = useMemo(() => {
    const m0 = shape.first;

    // 1. Pivot: one series per column value (the Total column is left out), one group per detail row.
    if (pivot && pivot.rows?.length && pivot.columns?.length) {
      const detail = pivot.rows.filter((r) => r.level === pivot.rowDims.length).slice(0, 15);
      const cols = pivot.columns.filter((c) => c.kind !== "total").slice(0, 8);
      if (!detail.length || !cols.length) return null;
      const isLine = chartType === "line";
      const labels = detail.map(pivotRowLabel);
      return {
        tooltip: { trigger: "axis", axisPointer: { type: isLine ? "line" : "shadow" }, valueFormatter: fmt(m0) },
        legend: { top: 0, type: "scroll" },
        grid: { left: 72, right: 16, top: 38, bottom: 54 },
        xAxis: { type: "category", boundaryGap: !isLine, data: labels, axisLabel: { rotate: labels.some((l) => l.length > 10) ? 25 : 0, interval: 0 } },
        yAxis: { type: "value", axisLabel: { formatter: fmtAxis(m0) } },
        series: cols.map((c) => ({
          name: c.label,
          type: isLine ? "line" : "bar",
          smooth: false,
          stack: chartType === "stacked" ? "total" : undefined,
          data: detail.map((r) => (r.cells[c.key] == null ? null : Number(r.cells[c.key]))),
        })),
      };
    }

    const rows = (data?.rows || []).filter((r) => !isSubtotalRow(r, dims, mode));
    if (!rows.length) return null;

    // 2. Over time: periods across, a line (or bars) per value of the other dimension for the first measure, or
    //    one line per same-unit measure when time is the only dimension.
    if (shape.overTime) {
      const periods = [...new Set(rows.map((r) => cellText(r, shape.timeDim, mode)))].sort();
      let lines;
      if (shape.otherDim) {
        const totals = new Map();
        for (const r of rows) {
          const k = cellText(r, shape.otherDim, mode);
          totals.set(k, (totals.get(k) || 0) + Math.abs(Number(r[m0]) || 0));
        }
        const keep = [...totals.entries()].sort((a, b) => b[1] - a[1]).slice(0, MAX_LINES).map(([k]) => k);
        lines = keep.map((k) => {
          const at = new Map(rows.filter((r) => cellText(r, shape.otherDim, mode) === k).map((r) => [cellText(r, shape.timeDim, mode), r[m0]]));
          return { name: k, data: periods.map((p) => (at.get(p) == null ? null : Number(at.get(p)))) };
        });
      } else {
        lines = shape.drawn.map((m) => {
          const at = new Map(rows.map((r) => [cellText(r, shape.timeDim, mode), r[m]]));
          return { name: measureLabel(m), data: periods.map((p) => (at.get(p) == null ? null : Number(at.get(p)))) };
        });
      }
      const isLine = chartType === "line";
      return {
        tooltip: { trigger: "axis", valueFormatter: fmt(m0) },
        legend: lines.length > 1 ? { top: 0, type: "scroll" } : undefined,
        grid: { left: 72, right: 20, top: lines.length > 1 ? 38 : 16, bottom: 40 },
        xAxis: { type: "category", boundaryGap: !isLine, data: periods },
        yAxis: { type: "value", axisLabel: { formatter: fmtAxis(m0) } },
        series: lines.map((l) => ({
          name: l.name,
          type: isLine ? "line" : "bar",
          smooth: false,
          showSymbol: periods.length <= 24,
          connectNulls: false,
          stack: chartType === "stacked" ? "total" : undefined,
          data: l.data,
        })),
      };
    }

    // 3. Everything else: a bar (or line) per row, same-unit measures side by side.
    const items = series?.items || [];
    if (!items.length) return null;
    const labels = items.map((i) => i.label);
    const shown = rows.slice(0, items.length);
    const valuesOf = (m) => shown.map((r) => (r[m] == null ? null : Number(r[m])));

    if (chartType === "pie") {
      return {
        tooltip: { trigger: "item", formatter: (p) => `${p.name}: ${fmt(m0)(p.value)} (${p.percent}% of the rows charted)` },
        legend: { top: 0, type: "scroll" },
        series: [
          {
            name: measureLabel(m0),
            type: "pie",
            radius: ["42%", "72%"],
            center: ["50%", "56%"],
            itemStyle: { borderRadius: 4, borderWidth: 2 },
            label: { formatter: "{b}: {d}%" },
            data: items.map((it) => ({ name: it.label, value: Math.max(0, Number(it.value || 0)) })),
          },
        ],
      };
    }

    if (chartType === "line") {
      return {
        tooltip: { trigger: "axis", valueFormatter: fmt(m0) },
        legend: shape.drawn.length > 1 ? { top: 0, type: "scroll" } : undefined,
        grid: { left: 72, right: 20, top: shape.drawn.length > 1 ? 38 : 16, bottom: 48 },
        xAxis: { type: "category", boundaryGap: false, data: labels, axisLabel: { rotate: labels.some((l) => l.length > 10) ? 25 : 0 } },
        yAxis: { type: "value", axisLabel: { formatter: fmtAxis(m0) } },
        series: shape.drawn.map((m) => ({ name: measureLabel(m), type: "line", smooth: false, data: valuesOf(m) })),
      };
    }

    return {
      tooltip: { trigger: "axis", axisPointer: { type: "shadow" }, valueFormatter: fmt(m0) },
      legend: shape.drawn.length > 1 ? { top: 0, type: "scroll" } : undefined,
      grid: { left: 160, right: 24, top: shape.drawn.length > 1 ? 38 : 12, bottom: 28 },
      xAxis: { type: "value", axisLabel: { formatter: fmtAxis(m0) } },
      yAxis: { type: "category", inverse: true, data: labels, axisLabel: { width: 145, overflow: "truncate" } },
      series: shape.drawn.map((m) => ({ name: measureLabel(m), type: "bar", stack: chartType === "stacked" ? "total" : undefined, data: valuesOf(m) })),
    };
  }, [series, data, dims, mode, pivot, chartType, shape]);

  if (!option) return null;

  const rowCount = series?.items?.length || 1;
  const tall = shape.overTime || pivot || chartType === "pie" || chartType === "line";
  const height = tall ? 330 : Math.max(240, Math.min(480, rowCount * 30 + 60));
  const notDrawn = (measures || []).filter((m) => !shape.drawn.includes(m) && m !== "cost_coverage_pct");

  let caption;
  if (pivot) caption = `${measureLabel(shape.first)} by ${pivot.rowDims.map(dimLabel).join(" and ").toLowerCase()}, one series per ${dimLabel(pivot.colDim).toLowerCase()}.`;
  else if (shape.overTime)
    caption = `${shape.otherDim ? `${measureLabel(shape.first)} per ${dimLabel(shape.otherDim).toLowerCase()}` : shape.drawn.map(measureLabel).join(", ")} by ${dimLabel(shape.timeDim).toLowerCase()}.`;
  else caption = `${shape.drawn.map(measureLabel).join(", ")}, detail rows only.${series?.hidden ? ` ${series.hidden} more rows are in the table.` : ""}`;
  if (notDrawn.length && !pivot) caption += ` ${notDrawn.map(measureLabel).join(", ")} ${notDrawn.length === 1 ? "is" : "are"} in the table only.`;

  return (
    <figure className="olap-chart">
      <div className="olap-row mb-2" style={{ gap: "6px", flexWrap: "wrap" }} role="group" aria-label="Chart type">
        {shape.types.map((t) => (
          <button
            key={t.key}
            type="button"
            aria-pressed={chartType === t.key}
            className={chartType === t.key ? "olap-small-btn" : "ghost olap-small-btn"}
            onClick={() => setChosen(t.key)}
          >
            {t.label}
          </button>
        ))}
      </div>
      <EChartBox option={option} height={height} ariaLabel={`${measureLabel(shape.first)} ${chartType} chart`} />
      <figcaption className="muted small">{caption}</figcaption>
    </figure>
  );
}
