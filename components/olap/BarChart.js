"use client";

import { useMemo } from "react";
import EChartBox from "../EChartBox";
import { formatMeasure, measureInfo, measureLabel } from "../../lib/olap";

const PALETTE = ["#6366f1", "#0ea5e9", "#10b981", "#f59e0b", "#ec4899", "#8b5cf6"];

/**
 * Apache ECharts comparison chart for OLAP Explorer.
 * Supports multi-measure comparison in Table mode and grouped series in Pivot mode.
 */
export default function BarChart({ series, measure, data, dims = [], mode = "group", measures = [], pivot = null }) {
  const option = useMemo(() => {
    // 1. Pivot mode: grouped comparison bars across pivot columns
    if (pivot && pivot.rows?.length && pivot.columns?.length) {
      const topRows = pivot.rows.filter((r) => !r.isTotal).slice(0, 15);
      if (!topRows.length) return null;
      const colNames = pivot.columns.slice(0, 8).map((c) => c.label || c.key || String(c));
      const rowLabels = topRows.map((r) => r.label || r.keys?.join(" · ") || "Row");
      return {
        color: PALETTE,
        tooltip: {
          trigger: "axis",
          axisPointer: { type: "shadow" },
          valueFormatter: (val) => formatMeasure(pivot.measure || measure, val, { compact: false }),
        },
        legend: { top: 0, type: "scroll" },
        grid: { left: 64, right: 16, top: 36, bottom: 54 },
        xAxis: {
          type: "category",
          data: rowLabels,
          axisLabel: { rotate: rowLabels.some((l) => l.length > 10) ? 25 : 0, interval: 0 },
        },
        yAxis: {
          type: "value",
          axisLabel: { formatter: (v) => formatMeasure(pivot.measure || measure, v, { compact: true }) },
        },
        series: pivot.columns.slice(0, 8).map((col, ci) => ({
          name: colNames[ci],
          type: "bar",
          data: topRows.map((r) => {
            const cell = r.cells?.[col.key ?? col] ?? r.values?.[ci];
            return cell == null ? 0 : Number(cell);
          }),
        })),
      };
    }

    // 2. Detail rows mode: compare up to 3 numeric measures side-by-side
    const items = series?.items || [];
    if (!items.length) return null;
    const activeMeasures = (measures.length ? measures : [measure]).slice(0, 3);
    const detailRows = (data?.rows || []).filter((r) => mode === "group" || dims.every((d) => !r[`${d}_is_total`]));
    const labels = items.map((i) => i.label);

    return {
      color: PALETTE,
      tooltip: {
        trigger: "axis",
        axisPointer: { type: "shadow" },
      },
      legend: activeMeasures.length > 1 ? { top: 0, type: "scroll" } : undefined,
      grid: { left: 160, right: 24, top: activeMeasures.length > 1 ? 36 : 12, bottom: 28 },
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
        data: items.map((it, idx) => {
          if (mi === 0) return it.value;
          const row = detailRows[idx];
          return row && row[m] != null ? Number(row[m]) : null;
        }),
      })),
    };
  }, [series, measure, data, dims, mode, measures, pivot]);

  if (!option) return null;

  const rowCount = pivot ? Math.min(15, pivot.rows.length) : series?.items?.length || 1;
  const height = pivot ? 320 : Math.max(220, Math.min(480, rowCount * 30 + 60));

  return (
    <figure className="olap-chart">
      <EChartBox option={option} height={height} ariaLabel={`${measureInfo(measure).label} comparison chart`} />
      <figcaption className="muted small">
        {pivot
          ? `${measureInfo(pivot.measure || measure).label} grouped comparison across ${pivot.columns.length} columns.`
          : `${measureInfo(measure).label}${measures.length > 1 ? ` (comparing ${measures.slice(0, 3).map(measureLabel).join(", ")})` : ""}, detail rows only.${series?.hidden ? ` ${series.hidden} more rows are in the table.` : ""}`}
      </figcaption>
    </figure>
  );
}
