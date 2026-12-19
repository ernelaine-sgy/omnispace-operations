"use client";

import { useMemo, useState } from "react";
import EChartBox from "../EChartBox";
import { formatMeasure, measureInfo, measureLabel } from "../../lib/olap";

const PALETTE = ["#6366f1", "#0ea5e9", "#10b981", "#f59e0b", "#ec4899", "#8b5cf6", "#14b8a6", "#f97316"];

/**
 * Multi-chart Apache ECharts visualizer for OLAP Explorer.
 * Supports Bar, Stacked Bar, Line/Area, and Donut/Pie views across both Detail and Pivot modes.
 */
export default function BarChart({ series, measure, data, dims = [], mode = "group", measures = [], pivot = null }) {
  const [chartType, setChartType] = useState("bar"); // bar | stacked | line | pie

  const option = useMemo(() => {
    const activeMeasure = pivot ? pivot.measure || measure : measure;

    // 1. Pivot mode: compare pivot columns across pivot rows
    if (pivot && pivot.rows?.length && pivot.columns?.length) {
      const topRows = pivot.rows.filter((r) => !r.isTotal).slice(0, 15);
      if (!topRows.length) return null;
      const cols = pivot.columns.slice(0, 8);
      const colNames = cols.map((c) => c.label || c.key || String(c));
      const rowLabels = topRows.map((r) => r.label || r.keys?.join(" · ") || "Row");

      if (chartType === "pie") {
        // Pie/Donut of row totals for the selected pivot measure
        return {
          color: PALETTE,
          tooltip: {
            trigger: "item",
            formatter: (p) => `${p.name}: ${formatMeasure(activeMeasure, p.value, { compact: false })} (${p.percent}%)`,
          },
          legend: { top: 0, type: "scroll" },
          series: [
            {
              name: measureLabel(activeMeasure),
              type: "pie",
              radius: ["42%", "72%"],
              center: ["50%", "56%"],
              itemStyle: { borderRadius: 4, borderWidth: 2 },
              label: { formatter: "{b}: {d}%" },
              data: topRows.slice(0, 10).map((r, ri) => {
                const total = cols.reduce((sum, c, ci) => {
                  const v = r.cells?.[c.key ?? c] ?? r.values?.[ci];
                  return sum + (v == null ? 0 : Number(v));
                }, 0);
                return { name: rowLabels[ri], value: Math.max(0, total) };
              }),
            },
          ],
        };
      }

      const isLine = chartType === "line";
      return {
        color: PALETTE,
        tooltip: {
          trigger: "axis",
          axisPointer: { type: isLine ? "line" : "shadow" },
          valueFormatter: (val) => formatMeasure(activeMeasure, val, { compact: false }),
        },
        legend: { top: 0, type: "scroll" },
        grid: { left: 64, right: 16, top: 38, bottom: 54 },
        xAxis: {
          type: "category",
          boundaryGap: !isLine,
          data: rowLabels,
          axisLabel: { rotate: rowLabels.some((l) => l.length > 10) ? 25 : 0, interval: 0 },
        },
        yAxis: {
          type: "value",
          axisLabel: { formatter: (v) => formatMeasure(activeMeasure, v, { compact: true }) },
        },
        series: cols.map((col, ci) => ({
          name: colNames[ci],
          type: isLine ? "line" : "bar",
          smooth: isLine ? 0.25 : undefined,
          stack: chartType === "stacked" ? "total" : undefined,
          data: topRows.map((r) => {
            const cell = r.cells?.[col.key ?? cKey(col)] ?? r.values?.[ci];
            return cell == null ? 0 : Number(cell);
          }),
        })),
      };
    }

    // 2. Detail rows mode
    const items = series?.items || [];
    if (!items.length) return null;
    const activeMeasures = (measures.length ? measures : [measure]).slice(0, 4);
    const detailRows = (data?.rows || []).filter((r) => mode === "group" || dims.every((d) => !r[`${d}_is_total`]));
    const labels = items.map((i) => i.label);

    if (chartType === "pie") {
      return {
        color: PALETTE,
        tooltip: {
          trigger: "item",
          formatter: (p) => `${p.name}: ${formatMeasure(activeMeasures[0], p.value, { compact: false })} (${p.percent}%)`,
        },
        legend: { top: 0, type: "scroll" },
        series: [
          {
            name: measureLabel(activeMeasures[0]),
            type: "pie",
            radius: ["42%", "72%"],
            center: ["50%", "56%"],
            itemStyle: { borderRadius: 4, borderWidth: 2 },
            label: { formatter: "{b}: {d}%" },
            data: items.slice(0, 10).map((it) => ({ name: it.label, value: Math.max(0, Number(it.value || 0)) })),
          },
        ],
      };
    }

    if (chartType === "line") {
      return {
        color: PALETTE,
        tooltip: { trigger: "axis" },
        legend: activeMeasures.length > 1 ? { top: 0, type: "scroll" } : undefined,
        grid: { left: 64, right: 20, top: activeMeasures.length > 1 ? 38 : 16, bottom: 48 },
        xAxis: {
          type: "category",
          boundaryGap: false,
          data: labels,
          axisLabel: { rotate: labels.some((l) => l.length > 10) ? 25 : 0 },
        },
        yAxis: {
          type: "value",
          axisLabel: { formatter: (v) => formatMeasure(activeMeasures[0], v, { compact: true }) },
        },
        series: activeMeasures.map((m, mi) => ({
          name: measureLabel(m),
          type: "line",
          smooth: 0.25,
          areaStyle: activeMeasures.length === 1 ? { opacity: 0.14 } : undefined,
          data: items.map((it, idx) => (mi === 0 ? it.value : detailRows[idx]?.[m] != null ? Number(detailRows[idx][m]) : null)),
        })),
      };
    }

    // Horizontal Bar or Stacked Bar
    return {
      color: PALETTE,
      tooltip: { trigger: "axis", axisPointer: { type: "shadow" } },
      legend: activeMeasures.length > 1 ? { top: 0, type: "scroll" } : undefined,
      grid: { left: 160, right: 24, top: activeMeasures.length > 1 ? 38 : 12, bottom: 28 },
      xAxis: {
        type: "value",
        axisLabel: { formatter: (v) => formatMeasure(activeMeasures[0], v, { compact: true }) },
      },
      yAxis: {
        type: "category",
        inverse: true,
        data: labels,
        axisLabel: { width: 145, overflow: "truncate" },
      },
      series: activeMeasures.map((m, mi) => ({
        name: measureLabel(m),
        type: "bar",
        stack: chartType === "stacked" ? "total" : undefined,
        data: items.map((it, idx) => {
          if (mi === 0) return it.value;
          const row = detailRows[idx];
          return row && row[m] != null ? Number(row[m]) : null;
        }),
      })),
    };
  }, [series, measure, data, dims, mode, measures, pivot, chartType]);

  if (!option) return null;

  const rowCount = pivot ? Math.min(15, pivot.rows.length) : series?.items?.length || 1;
  const height = chartType === "pie" || chartType === "line" || pivot ? 330 : Math.max(240, Math.min(480, rowCount * 30 + 60));

  return (
    <figure className="olap-chart">
      <div className="olap-row mb-2" style={{ gap: "6px", flexWrap: "wrap" }} role="group" aria-label="Chart type">
        {[
          { key: "bar", label: "Bar" },
          { key: "stacked", label: "Stacked Bar" },
          { key: "line", label: "Line / Trend" },
          { key: "pie", label: "Donut / Pie" },
        ].map((t) => (
          <button
            key={t.key}
            type="button"
            className={chartType === t.key ? "olap-small-btn" : "ghost olap-small-btn"}
            onClick={() => setChartType(t.key)}
          >
            {t.label}
          </button>
        ))}
      </div>
      <EChartBox option={option} height={height} ariaLabel={`${measureInfo(measure).label} ${chartType} chart`} />
      <figcaption className="muted small">
        {pivot
          ? `${measureInfo(pivot.measure || measure).label} across ${pivot.columns.length} columns.`
          : `${measureInfo(measure).label}${measures.length > 1 && chartType !== "pie" ? ` (comparing ${measures.slice(0, 4).map(measureLabel).join(", ")})` : ""}, detail rows only.${series?.hidden ? ` ${series.hidden} more rows are in the table.` : ""}`}
      </figcaption>
    </figure>
  );
}

function cKey(col) {
  return col?.key ?? col;
}
