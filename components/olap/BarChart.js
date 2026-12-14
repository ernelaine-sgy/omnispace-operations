"use client";

import { formatMeasure, measureInfo } from "../../lib/olap";

// Horizontal bars for the first measure over the detail rows. Missing values get no bar and say so.
export default function BarChart({ series, measure }) {
  const { items, hidden } = series;
  if (!items.length) return null;
  const values = items.map((i) => i.value).filter((v) => v != null);
  const max = Math.max(0, ...values);
  const min = Math.min(0, ...values);
  const span = max - min || 1;
  const rowH = 26;
  const labelW = 210;
  const valueW = 130;
  const W = 760;
  const plotW = W - labelW - valueW;
  const x0 = labelW + ((0 - min) / span) * plotW;
  const H = items.length * rowH + 8;
  const cut = (s) => (s.length > 30 ? `${s.slice(0, 29)}…` : s);
  return (
    <figure className="olap-chart">
      <svg viewBox={`0 0 ${W} ${H}`} className="chart" role="img" aria-label={`${measureInfo(measure).label} by row`}>
        <line x1={x0} x2={x0} y1={0} y2={H} className="grid" />
        {items.map((it, i) => {
          const y = i * rowH + 4;
          const w = it.value == null ? 0 : (Math.abs(it.value) / span) * plotW;
          const x = it.value != null && it.value < 0 ? x0 - w : x0;
          return (
            <g key={i}>
              <text x={labelW - 8} y={y + 16} textAnchor="end" className="axis">
                {cut(it.label)}
                <title>{it.label}</title>
              </text>
              {it.value != null ? <rect x={x} y={y + 3} width={Math.max(w, 1)} height={rowH - 8} rx="2" className="bar" /> : null}
              <text x={W - 4} y={y + 16} textAnchor="end" className="axis">
                {formatMeasure(measure, it.value, { compact: true })}
              </text>
            </g>
          );
        })}
      </svg>
      <figcaption className="muted small">
        {measureInfo(measure).label}, detail rows only (subtotals are in the table).
        {hidden ? ` ${hidden} more rows are in the table.` : ""}
      </figcaption>
    </figure>
  );
}
