"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import * as echarts from "echarts";

function detectDark() {
  if (typeof document === "undefined") return false;
  return (
    document.documentElement.getAttribute("data-theme") === "dark" ||
    Boolean(document.querySelector(".theme-dark"))
  );
}

/**
 * Reusable Apache ECharts container with ResizeObserver, dark/light theme sync, and clean disposal.
 */
export default function EChartBox({ option, height = 320, ariaLabel = "Chart" }) {
  const hostRef = useRef(null);
  const chartRef = useRef(null);
  const [isDark, setIsDark] = useState(false);

  useEffect(() => {
    setIsDark(detectDark());
    const obs = new MutationObserver(() => setIsDark(detectDark()));
    obs.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme", "class"] });
    const root = document.querySelector(".theme-root");
    if (root) obs.observe(root, { attributes: true, attributeFilter: ["class"] });
    return () => obs.disconnect();
  }, []);

  useEffect(() => {
    const el = hostRef.current;
    if (!el) return undefined;
    const chart = echarts.init(el);
    chartRef.current = chart;

    const ro = new ResizeObserver(() => {
      chart.resize();
    });
    ro.observe(el);

    return () => {
      ro.disconnect();
      chart.dispose();
      chartRef.current = null;
    };
  }, []);

  const themedOption = useMemo(() => {
    if (!option) return null;
    const ink = isDark ? "#e2e8f0" : "#334155";
    const muted = isDark ? "#94a3b8" : "#64748b";
    const split = isDark ? "rgba(148,163,184,0.16)" : "rgba(15,23,42,0.08)";
    const tipBg = isDark ? "#1e293b" : "#ffffff";
    const tipBorder = isDark ? "#334155" : "#e2e8f0";

    const patchAxis = (ax) =>
      ax
        ? {
            ...ax,
            axisLabel: { color: muted, ...(ax.axisLabel || {}) },
            axisLine: { lineStyle: { color: split }, ...(ax.axisLine || {}) },
            splitLine: { lineStyle: { color: split }, ...(ax.splitLine || {}) },
          }
        : ax;

    return {
      backgroundColor: "transparent",
      textStyle: { color: ink, fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif" },
      ...option,
      legend: option.legend ? { textStyle: { color: ink }, ...option.legend } : undefined,
      tooltip: option.tooltip
        ? {
            backgroundColor: tipBg,
            borderColor: tipBorder,
            textStyle: { color: ink },
            ...option.tooltip,
          }
        : undefined,
      xAxis: Array.isArray(option.xAxis) ? option.xAxis.map(patchAxis) : patchAxis(option.xAxis),
      yAxis: Array.isArray(option.yAxis) ? option.yAxis.map(patchAxis) : patchAxis(option.yAxis),
    };
  }, [option, isDark]);

  useEffect(() => {
    if (chartRef.current && themedOption) {
      chartRef.current.setOption(themedOption, { notMerge: true });
    }
  }, [themedOption]);

  return (
    <div
      ref={hostRef}
      role="img"
      aria-label={ariaLabel}
      style={{ width: "100%", height: `${height}px` }}
    />
  );
}
