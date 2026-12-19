"use client";

import { useEffect, useRef } from "react";
import * as echarts from "echarts";

/**
 * Reusable Apache ECharts container with ResizeObserver and clean disposal.
 */
export default function EChartBox({ option, height = 320, ariaLabel = "Chart" }) {
  const hostRef = useRef(null);
  const chartRef = useRef(null);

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

  useEffect(() => {
    if (chartRef.current && option) {
      chartRef.current.setOption(option, { notMerge: true });
    }
  }, [option]);

  return (
    <div
      ref={hostRef}
      role="img"
      aria-label={ariaLabel}
      style={{ width: "100%", height: `${height}px` }}
    />
  );
}
