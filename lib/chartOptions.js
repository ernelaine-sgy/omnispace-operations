// Apache ECharts option builders (Enterprise BI specification 08). Pure functions of data and a palette, so the same
// option is drawn in the browser and checked in tests (scripts/test_decision.mjs renders them on the server with
// ECharts' SVG renderer). No 3D, zero-based value axes, signed contributions that reconcile.

export const DEFAULT_PALETTE = {
  ink: "#0f172a",
  muted: "#56657b",
  line: "#e2e8f0",
  surface: "#ffffff",
  total: "#4f46e5",
  up: "#16a34a",
  down: "#dc2626",
  accent: "#087f97",
  font: "Inter, system-ui, sans-serif",
};

const axisLabel = (p) => ({ color: p.muted, fontFamily: p.font, fontSize: 12 });

// Profit bridge waterfall from lib/decision.waterfallRows. Two stacked bar series: an invisible base and the visible
// movement. `money` formats amounts for labels and tooltips.
export function waterfallOption(rows, { palette = DEFAULT_PALETTE, money = (v) => String(v), title = "" } = {}) {
  const p = { ...DEFAULT_PALETTE, ...palette };
  const colour = (r) => (r.kind === "total" ? p.total : r.kind === "up" ? p.up : p.down);
  const minBase = Math.min(0, ...rows.map((r) => r.base));
  const axisMin = waterfallAxisMin(rows);
  return {
    aria: { enabled: true, decal: { show: false } },
    animationDuration: 300,
    title: title ? { text: title, left: 0, textStyle: { color: p.ink, fontSize: 14, fontWeight: 600, fontFamily: p.font } } : undefined,
    grid: { left: 8, right: 16, top: title ? 48 : 28, bottom: 8, containLabel: true },
    tooltip: {
      trigger: "item",
      confine: true,
      formatter: (params) => {
        const r = rows[params.dataIndex];
        if (!r) return "";
        const amount = r.kind === "total" ? money(r.amount) : `${r.amount >= 0 ? "+" : "−"}${money(Math.abs(r.amount))}`;
        return `<strong>${r.label}</strong><br/>${amount}${r.explain ? `<br/><span style="opacity:.75">${r.explain}</span>` : ""}`;
      },
    },
    xAxis: {
      type: "category",
      data: rows.map((r) => r.label),
      axisTick: { show: false },
      axisLine: { lineStyle: { color: p.line } },
      axisLabel: { ...axisLabel(p), interval: 0, width: 84, overflow: "break" },
    },
    yAxis: {
      type: "value",
      min: axisMin != null ? axisMin : minBase < 0 ? undefined : 0,
      axisLabel: { ...axisLabel(p), formatter: (v) => money(v) },
      splitLine: { lineStyle: { color: p.line } },
    },
    // When the steps are small next to the totals, the axis starts above zero so the steps can be read; the chart says so.
    graphic: axisMin != null
      ? [{ type: "text", right: 16, top: 4, style: { text: `Axis starts at ${money(axisMin)}, not zero`, fill: p.muted, font: `12px ${p.font}` } }]
      : undefined,
    series: [
      {
        name: "base",
        type: "bar",
        stack: "bridge",
        silent: true,
        itemStyle: { color: "transparent", borderColor: "transparent" },
        emphasis: { disabled: true },
        tooltip: { show: false },
        data: rows.map((r) => r.base),
      },
      {
        name: "Gross profit",
        type: "bar",
        stack: "bridge",
        barMaxWidth: 56,
        cursor: "pointer",
        data: rows.map((r) => ({ value: r.value, itemStyle: { color: colour(r), borderRadius: 3 } })),
        label: {
          show: true,
          position: "top",
          color: p.ink,
          fontFamily: p.font,
          fontSize: 12,
          formatter: (params) => {
            const r = rows[params.dataIndex];
            return r.kind === "total" ? money(r.amount) : `${r.amount >= 0 ? "+" : "−"}${money(Math.abs(r.amount))}`;
          },
        },
      },
    ],
  };
}

// A waterfall whose steps are small against its totals is unreadable from zero. Returns a round axis start below the
// lowest step when every bar stays above zero and the steps span under a third of the largest total; otherwise null.
export function waterfallAxisMin(rows) {
  if (!rows?.length) return null;
  const steps = rows.filter((r) => r.kind !== "total");
  const totals = rows.filter((r) => r.kind === "total");
  if (!steps.length || !totals.length) return null;
  const low = Math.min(...steps.map((r) => r.base), ...totals.map((r) => r.end));
  const high = Math.max(...rows.map((r) => r.base + r.value));
  const top = Math.max(...totals.map((r) => r.end));
  if (low <= 0 || top <= 0) return null;
  const span = high - Math.min(...steps.map((r) => r.base));
  if (span >= top / 3) return null;
  const target = low - Math.max(span, high - low) * 0.5;
  if (target <= 0) return null;
  const mag = 10 ** Math.floor(Math.log10(Math.max(span, 1)));
  const min = Math.floor(target / mag) * mag;
  return min > 0 ? min : null;
}

// Change in gross profit by group (category, channel, ...): a diverging horizontal bar, largest movement on top.
export function contributionOption(groups, { palette = DEFAULT_PALETTE, money = (v) => String(v), limit = 8 } = {}) {
  const p = { ...DEFAULT_PALETTE, ...palette };
  const top = [...(groups || [])].sort((a, b) => Math.abs(b.change) - Math.abs(a.change)).slice(0, limit).reverse();
  return {
    aria: { enabled: true, decal: { show: false } },
    animationDuration: 300,
    grid: { left: 8, right: 56, top: 8, bottom: 8, containLabel: true },
    tooltip: {
      trigger: "item",
      confine: true,
      formatter: (params) => {
        const g = top[params.dataIndex];
        if (!g) return "";
        const m = (v) => (v == null ? "N/A" : `${Number(v).toFixed(1)}%`);
        return `<strong>${g.group}</strong><br/>Change ${g.change >= 0 ? "+" : "−"}${money(Math.abs(g.change))}<br/>Margin ${m(g.prior_margin_pct)} → ${m(g.current_margin_pct)}`;
      },
    },
    // The chart sits in a narrow column beside the waterfall, so the money axis gets few ticks and drops any label that
    // would touch its neighbour (user report, 22 Dec 2026: "-₱10K ₱0 ₱10K₱20K…" ran together). Each bar carries its
    // own amount, so the axis only needs to show the scale.
    xAxis: {
      type: "value",
      splitNumber: 3,
      axisLabel: { ...axisLabel(p), formatter: (v) => money(v), hideOverlap: true },
      splitLine: { lineStyle: { color: p.line } },
    },
    yAxis: { type: "category", data: top.map((g) => g.group), axisTick: { show: false }, axisLine: { lineStyle: { color: p.line } }, axisLabel: axisLabel(p) },
    series: [
      {
        name: "Change in gross profit",
        type: "bar",
        barMaxWidth: 20,
        cursor: "pointer",
        data: top.map((g) => ({ value: Number(g.change), itemStyle: { color: g.change >= 0 ? p.up : p.down, borderRadius: 3 } })),
        label: {
          show: true,
          position: "right",
          color: p.ink,
          fontFamily: p.font,
          fontSize: 12,
          formatter: (params) => `${params.value >= 0 ? "+" : "−"}${money(Math.abs(params.value))}`,
        },
      },
    ],
    _groups: top.map((g) => g.group),
  };
}

// Plain-text summary for screen readers and for the "show as table" fallback (spec 08: accessible text summaries).
export function waterfallSummary(rows, money) {
  return rows
    .map((r) => (r.kind === "total" ? `${r.label}: ${money(r.amount)}` : `${r.label}: ${r.amount >= 0 ? "plus" : "minus"} ${money(Math.abs(r.amount))}`))
    .join("; ");
}
