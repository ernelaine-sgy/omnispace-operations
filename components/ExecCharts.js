"use client";

// Small SVG charts for the Executive View and the System Dashboard. No chart library: the app has none yet, and the
// specification's ECharts move belongs to its own reviewed step.

import { compact, dayLabel, displayMoney } from "../lib/format";

// Company colours from the brand gradient. Never green or red for a company (specification, interaction standards).
export const COMPANY_COLORS = ["#4f46e5", "#06b6d4", "#8b5cf6", "#2563eb", "#64748b"];

// One line per store. A day a store sent nothing breaks its line (no drawing across gaps); a lone day is a dot.
export function StoreTrendChart({ byOrg, currency }) {
  const { dates, series } = byOrg;
  if (!series.length) return <p className="muted small">No sales data in this period.</p>;
  const W = 760;
  const H = 200;
  const top = 12;
  const bottom = 24;
  const max = Math.max(1, ...series.flatMap((s) => s.points.filter((v) => v != null)));
  const step = dates.length > 1 ? W / (dates.length - 1) : W;
  const x = (i) => (dates.length > 1 ? i * step : W / 2);
  const y = (v) => top + (H - top - bottom) * (1 - v / max);
  const labelEvery = Math.max(1, Math.ceil(dates.length / 6));

  function segments(points) {
    const segs = [];
    let cur = [];
    points.forEach((v, i) => {
      if (v == null) {
        if (cur.length) segs.push(cur);
        cur = [];
      } else cur.push([i, v]);
    });
    if (cur.length) segs.push(cur);
    return segs;
  }

  return (
    <>
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={`Daily net sales by store: ${series.map((s) => s.org_code).join(", ")}`} className="chart">
        <line x1="0" x2={W} y1={y(max)} y2={y(max)} className="grid" />
        <text x="2" y={y(max) - 3} className="axis">
          {compact(max)}
        </text>
        <line x1="0" x2={W} y1={H - bottom} y2={H - bottom} className="grid" />
        {series.map((s, si) => {
          const color = COMPANY_COLORS[si % COMPANY_COLORS.length];
          return segments(s.points).map((seg) =>
            seg.length === 1 ? (
              <circle key={`${s.org_code}-${seg[0][0]}`} cx={x(seg[0][0])} cy={y(seg[0][1])} r="2.6" fill={color}>
                <title>{`${s.org_code}, ${dayLabel(dates[seg[0][0]])}: ${displayMoney(seg[0][1], { currency, exact: true })}`}</title>
              </circle>
            ) : (
              <path
                key={`${s.org_code}-${seg[0][0]}`}
                className="exec-line"
                stroke={color}
                d={seg.map(([i, v], k) => `${k ? "L" : "M"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("")}
              >
                <title>{`${s.org_code}: ${dayLabel(dates[seg[0][0]])} to ${dayLabel(dates[seg[seg.length - 1][0]])}`}</title>
              </path>
            ),
          );
        })}
        {dates.map((d, i) =>
          i % labelEvery === 0 ? (
            <text key={d} x={Math.min(W - 16, Math.max(16, x(i)))} y={H - 7} textAnchor="middle" className="axis">
              {d.slice(5)}
            </text>
          ) : null,
        )}
      </svg>
      <div className="exec-legend small muted">
        {series.map((s, si) => (
          <span key={s.org_code}>
            <i style={{ background: COMPANY_COLORS[si % COMPANY_COLORS.length] }} aria-hidden="true" />
            {s.org_code}
          </span>
        ))}
        <span>Breaks in a line are days with no data</span>
      </div>
    </>
  );
}

const OUTCOMES = [
  { key: "succeeded", label: "Succeeded", color: "#4f46e5" },
  { key: "partial", label: "Some records held", color: "#d97706" },
  { key: "failed", label: "Failed", color: "#dc2626" },
  { key: "cancelled", label: "Cancelled", color: "#94a3b8" },
];

// Completed sync runs per day, stacked by outcome; running ones are left out (specification, module 06).
export function RunOutcomesChart({ daily }) {
  const W = 760;
  const H = 170;
  const top = 10;
  const bottom = 24;
  const max = Math.max(1, ...daily.map((d) => d.total));
  const slot = W / daily.length;
  const bw = Math.max(4, Math.min(28, slot * 0.6));
  const h = (n) => ((H - top - bottom) * n) / max;
  return (
    <>
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Completed sync runs per day by outcome" className="chart">
        <line x1="0" x2={W} y1={H - bottom} y2={H - bottom} className="grid" />
        <text x="2" y={top + 8} className="axis">
          {max} runs
        </text>
        {daily.map((d, i) => {
          const x0 = i * slot + (slot - bw) / 2;
          let yCursor = H - bottom;
          return (
            <g key={d.date}>
              <title>{`${dayLabel(d.date)}: ${OUTCOMES.map((o) => `${d[o.key]} ${o.label.toLowerCase()}`).join(", ")}`}</title>
              {OUTCOMES.map((o) => {
                if (!d[o.key]) return null;
                const hh = h(d[o.key]);
                yCursor -= hh;
                return <rect key={o.key} x={x0} y={yCursor} width={bw} height={hh} fill={o.color} rx="2" />;
              })}
              {i % 2 === 0 ? (
                <text x={x0 + bw / 2} y={H - 7} textAnchor="middle" className="axis">
                  {d.date.slice(5)}
                </text>
              ) : null}
            </g>
          );
        })}
      </svg>
      <div className="exec-legend small muted">
        {OUTCOMES.map((o) => (
          <span key={o.key}>
            <i style={{ background: o.color, height: 10, width: 10 }} aria-hidden="true" />
            {o.label}
          </span>
        ))}
      </div>
    </>
  );
}
