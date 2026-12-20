"use client";

// Apache ECharts in React (Enterprise BI specification 08 and 13). Loads ECharts in the browser only, follows the
// light and dark theme through the CSS variables, resizes with its box, and always carries a text summary for screen
// readers. `option` is a function of the palette, so colours come from the theme, not from hard-coded values.

import { useEffect, useRef, useState } from "react";

function readPalette(el) {
  const css = getComputedStyle(el);
  const v = (name, fallback) => css.getPropertyValue(name).trim() || fallback;
  return {
    ink: v("--ink", "#0f172a"),
    muted: v("--muted", "#56657b"),
    line: v("--line", "#e2e8f0"),
    surface: v("--surface", "#ffffff"),
    total: v("--chart-violet", "#4f46e5"),
    up: v("--success", "#16a34a"),
    down: v("--error", "#dc2626"),
    accent: v("--chart-indigo", "#087f97"),
    font: css.fontFamily || "Inter, system-ui, sans-serif",
  };
}

export default function EChart({ option, height = 300, summary, onSelect, label }) {
  const box = useRef(null);
  const chart = useRef(null);
  const [failed, setFailed] = useState(false);
  const selectRef = useRef(onSelect);
  selectRef.current = onSelect;

  useEffect(() => {
    let disposed = false;
    let observer;
    let themeObserver;
    (async () => {
      try {
        const echarts = await import("echarts");
        if (disposed || !box.current) return;
        chart.current = echarts.init(box.current, null, { renderer: "svg" });
        const draw = () => {
          if (!chart.current || !box.current) return;
          const pal = readPalette(box.current);
          const opt = option(pal);
          const isDark =
            document.documentElement.getAttribute("data-theme") === "dark" ||
            Boolean(document.querySelector(".theme-dark"));
          const tipOpt = opt?.tooltip
            ? {
                backgroundColor: isDark ? "rgba(15, 23, 42, 0.78)" : "rgba(255, 255, 255, 0.80)",
                borderColor: isDark ? "rgba(255, 255, 255, 0.14)" : "rgba(255, 255, 255, 0.65)",
                textStyle: { color: pal.ink },
                extraCssText:
                  "backdrop-filter: blur(14px) saturate(145%); -webkit-backdrop-filter: blur(14px) saturate(145%); border-radius: 10px; box-shadow: 0 10px 28px rgba(15, 23, 42, 0.14);",
                ...opt.tooltip,
              }
            : undefined;
          chart.current.setOption({ ...opt, tooltip: tipOpt }, true);
        };
        draw();
        chart.current.on("click", (params) => selectRef.current && selectRef.current(params));
        observer = new ResizeObserver(() => chart.current && chart.current.resize());
        observer.observe(box.current);
        // Re-draw when the theme class on <html> changes (light/dark toggle).
        themeObserver = new MutationObserver(draw);
        themeObserver.observe(document.documentElement, { attributes: true, attributeFilter: ["class", "data-theme"] });
      } catch {
        if (!disposed) setFailed(true);
      }
    })();
    return () => {
      disposed = true;
      observer && observer.disconnect();
      themeObserver && themeObserver.disconnect();
      chart.current && chart.current.dispose();
      chart.current = null;
    };
    // the option function changes with the data; re-create on change
  }, [option]);

  return (
    <figure className="echart" aria-label={label}>
      <div ref={box} style={{ width: "100%", height }} role="img" aria-label={summary || label} />
      {failed ? <p className="form-error">The chart could not be drawn. The same figures are in the table below.</p> : null}
      {summary ? <figcaption className="sr-only">{summary}</figcaption> : null}
    </figure>
  );
}
