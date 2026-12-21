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

// Series colours follow the app's own chart tokens (the same order as the .series-1..4 classes used by the
// hand-drawn charts), so an organization keeps one colour across every chart, in light and dark.
const SERIES_TOKENS = [
  ["--chart-violet", "#8b5cf6"],
  ["--chart-indigo", "#4f46e5"],
  ["--chart-blue", "#2563eb"],
  ["--chart-cyan", "#087f97"],
  ["--chart-neutral", "#64748b"],
];
const EXTRA_SERIES = { light: ["#0d9488", "#d97706", "#db2777"], dark: ["#2dd4bf", "#fbbf24", "#f472b6"] };

function seriesPalette(isDark) {
  if (typeof document === "undefined") return SERIES_TOKENS.map(([, fb]) => fb);
  const host = document.querySelector(".theme-root") || document.documentElement;
  const css = getComputedStyle(host);
  return [...SERIES_TOKENS.map(([name, fb]) => css.getPropertyValue(name).trim() || fb), ...EXTRA_SERIES[isDark ? "dark" : "light"]];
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
    const tipBg = isDark ? "rgba(15, 23, 42, 0.78)" : "rgba(255, 255, 255, 0.80)";
    const tipBorder = isDark ? "rgba(255, 255, 255, 0.14)" : "rgba(255, 255, 255, 0.65)";
    const tipCss =
      "backdrop-filter: blur(14px) saturate(145%); -webkit-backdrop-filter: blur(14px) saturate(145%); border-radius: 10px; box-shadow: 0 10px 28px rgba(15, 23, 42, 0.14);";

    const patchAxis = (ax) =>
      ax
        ? {
            ...ax,
            axisLabel: { color: muted, ...(ax.axisLabel || {}) },
            axisLine: { lineStyle: { color: split }, ...(ax.axisLine || {}) },
            splitLine: { lineStyle: { color: split }, ...(ax.splitLine || {}) },
          }
        : ax;

    // A series (or a donut slice) may carry `colorIndex`: its place in the organization order, so one organization
    // keeps the same colour on every chart whatever the order or number of series drawn (see seriesClass in ui.js).
    const palette = option.color || seriesPalette(isDark);
    const fixed = (i) => (Number.isInteger(i) ? palette[i % palette.length] : undefined);
    const colourSeries = (sr) => {
      const c = fixed(sr.colorIndex);
      const data =
        sr.type === "pie" && Array.isArray(sr.data)
          ? sr.data.map((d) => (d && Number.isInteger(d.colorIndex) ? { ...d, itemStyle: { color: fixed(d.colorIndex), ...(d.itemStyle || {}) } } : d))
          : sr.data;
      if (!c) return { ...sr, data };
      return { ...sr, data, color: c, itemStyle: { color: c, ...(sr.itemStyle || {}) }, lineStyle: { color: c, ...(sr.lineStyle || {}) } };
    };

    return {
      backgroundColor: "transparent",
      textStyle: { color: ink, fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif" },
      ...option,
      color: palette,
      legend: option.legend ? { textStyle: { color: ink }, ...option.legend } : undefined,
      title: Array.isArray(option.title)
        ? option.title.map((t) => ({ ...t, textStyle: { color: ink, ...(t.textStyle || {}) } }))
        : option.title
          ? { ...option.title, textStyle: { color: ink, ...(option.title.textStyle || {}) } }
          : undefined,
      tooltip: option.tooltip
        ? {
            backgroundColor: tipBg,
            borderColor: tipBorder,
            textStyle: { color: ink },
            extraCssText: tipCss,
            ...option.tooltip,
          }
        : undefined,
      // Labels drawn on the chart use the page's text colour with no dark outline, so they stay readable on glass.
      series: (Array.isArray(option.series) ? option.series : option.series ? [option.series] : []).map(colourSeries).map((sr) => ({
        ...sr,
        label: sr.label || sr.type === "pie" ? { color: ink, textBorderWidth: 0, textShadowBlur: 0, ...(sr.label || {}) } : sr.label,
        labelLine: sr.type === "pie" ? { lineStyle: { color: muted }, ...(sr.labelLine || {}) } : sr.labelLine,
        itemStyle: sr.type === "pie" ? { borderColor: isDark ? "#161b25" : "#ffffff", ...(sr.itemStyle || {}) } : sr.itemStyle,
      })),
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
