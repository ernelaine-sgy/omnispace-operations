"use client";

// Charts for the Executive Dashboard and the System Dashboard, drawn as plain SVG in the portal design's colours.
// Chart choices (data review, Dec 2026):
// - Daily sales put every organization on one chart so they can be compared (the user's call, Dec 2026). A "% of
//   each organization's best day" view keeps a small store's trend readable. One organization alone gets a panel.
// - Inside a store's data, a day with no sale is 0; after its newest sales day the line stops (the panel is shaded
//   "no data yet") instead of falling to zero.
// - Every axis is labelled in pesos or runs, with gridlines, and the exact numbers are one click away.

import { useMemo, useState } from "react";
import { compact, dayLabel, displayMoney } from "../lib/format";
import { movingAverage, shortDay } from "../lib/executive.js";
import { GrainPicker, seriesClass } from "./ui";
import { bucketLabel, bucketSeries, grainNoun, resolveGrain, sameYearOf } from "../lib/periods.js";
import EChartBox from "./EChartBox";


// Round a maximum up to a readable axis top (1, 2, 2.5, 5 × 10^n) and give evenly spaced ticks.
export function niceAxis(max, steps = 4) {
  if (!(max > 0)) return { top: 1, ticks: [0, 1] };
  const raw = max / steps;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= raw);
  const top = step * Math.ceil(max / step);
  const ticks = [];
  for (let v = 0; v <= top + step / 2; v += step) ticks.push(v);
  return { top, ticks };
}

const peso = (v) => `₱${compact(v)}`;

function dateTicks(dates, count = 5) {
  if (!dates.length) return [];
  if (dates.length <= count) return dates.map((d, i) => i);
  const out = [];
  for (let k = 0; k < count; k++) out.push(Math.round((k * (dates.length - 1)) / (count - 1)));
  return [...new Set(out)];
}

function StorePanel({ s, labels, grain, index, name, wide = false, average = false }) {
  // Drawn at about its shown width so the axis text stays near 12px.
  const W = wide ? 1100 : 760;
  const H = 140;
  const left = 48;
  const right = 8;
  const top = 6;
  const bottom = 20;
  const { top: yTop, ticks } = niceAxis(s.max, 2);
  const n = labels.length;
  const plotW = W - left - right;
  const x = (i) => left + (n > 1 ? (i * plotW) / (n - 1) : plotW / 2);
  const y = (v) => top + (H - top - bottom) * (1 - v / yTop);
  const unit = grainNoun(grain);

  // Continuous runs of known values; null = no data.
  const runs = [];
  let cur = [];
  s.points.forEach((v, i) => {
    if (v == null) {
      if (cur.length) runs.push(cur);
      cur = [];
    } else cur.push([i, v]);
  });
  if (cur.length) runs.push(cur);
  const throughIdx = s.throughIdx ?? -1;
  const throughDay = s.throughDay || s.through;

  return (
    <div className={`multiple ${seriesClass(index)}`}>
      <div className="multiple-head">
        <strong>
          <i aria-hidden="true" />
          {name}
        </strong>
        <span className="muted">
          {displayMoney(s.total)} in the period · best {unit} {displayMoney(s.max)}
          {throughDay ? ` · no data after ${shortDay(throughDay)}` : ""}
        </span>
      </div>
      <svg
        viewBox={`0 0 ${W} ${H}`}
        className="chart"
        role="img"
        aria-label={`${name}: net sales by ${unit}, ${labels[0]} to ${labels[n - 1]}, best ${unit} ${displayMoney(s.max)}`}
      >
        {throughIdx >= 0 && throughIdx < n - 1 ? (
          <g>
            <rect className="no-data" x={x(throughIdx)} y={top} width={x(n - 1) - x(throughIdx)} height={H - top - bottom} rx="4" />
            <text className="axis" x={(x(throughIdx) + x(n - 1)) / 2} y={top + (H - top - bottom) / 2 + 4} textAnchor="middle">
              No data yet
            </text>
          </g>
        ) : null}
        {ticks.map((t) => (
          <g key={t}>
            <line className="grid" x1={left} x2={W - right} y1={y(t)} y2={y(t)} />
            <text className="axis" x={left - 6} y={y(t) + 4} textAnchor="end">
              {peso(t)}
            </text>
          </g>
        ))}
        {runs.map((run) =>
          run.length === 1 ? (
            <circle key={run[0][0]} className="series-dot" cx={x(run[0][0])} cy={y(run[0][1])} r="2.5" />
          ) : (
            <g key={run[0][0]}>
              <path
                className="series-area"
                d={`M${x(run[0][0])},${y(0)}${run.map(([i, v]) => `L${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("")}L${x(run[run.length - 1][0])},${y(0)}Z`}
              />
              <path className={`series-line${average ? " thin" : ""}`} d={run.map(([i, v], k) => `${k ? "L" : "M"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("")} />
            </g>
          ),
        )}
        {average
          ? (() => {
              const avg = movingAverage(s.points, 7);
              const segs = [];
              let cur = [];
              avg.forEach((v, i) => {
                if (v == null) {
                  if (cur.length > 1) segs.push(cur);
                  cur = [];
                } else cur.push([i, v]);
              });
              if (cur.length > 1) segs.push(cur);
              return segs.map((seg) => (
                <path key={`avg-${seg[0][0]}`} className="avg-line" d={seg.map(([i, v], k) => `${k ? "L" : "M"}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join("")} />
              ));
            })()
          : null}
        {s.points.map((v, i) =>
          v == null ? null : (
            <rect key={labels[i]} x={x(i) - plotW / n / 2} y={top} width={plotW / n} height={H - top - bottom} fill="transparent">
              <title>{`${name}, ${labels[i]}: ${displayMoney(v, { exact: true })}`}</title>
            </rect>
          ),
        )}
        {dateTicks(labels).map((i) => (
          <text key={labels[i]} className="axis" x={x(i)} y={H - 5} textAnchor={i === 0 ? "start" : i === n - 1 ? "end" : "middle"}>
            {labels[i]}
          </text>
        ))}
      </svg>
    </div>
  );
}

// Net sales: every organization on one chart (the user's call, Dec 2026), in pesos or as % of each organization's
// best day, week or month, which keeps a small store's trend readable next to the large ones. byOrg holds one point
// per day; the chart sums them by day, week, month, quarter or year ("Auto" picks from the period's length), so any
// period, from one day to all three years, reads clearly (user request, 21 Dec 2026).
export function StoreMultiples({ byOrg, names = {}, wide = false, average = false }) {
  const [chartMode, setChartMode] = useState("shared"); // shared | indexed
  const [grainChoice, setGrainChoice] = useState("auto");
  const grain = resolveGrain(grainChoice, byOrg.dates.length);
  const bucketed = useMemo(() => bucketSeries(byOrg, grain), [byOrg, grain]);
  const { dates: keys } = bucketed;
  const series = useMemo(
    () => bucketed.series.map((s) => ({ ...s, throughIdx: s.through ? keys.indexOf(s.through) : -1 })),
    [bucketed, keys],
  );
  const labels = useMemo(() => {
    const y = sameYearOf(keys);
    return keys.map((k) => bucketLabel(k, grain, y));
  }, [keys, grain]);
  const unit = grainNoun(grain);
  const order = Object.keys(names);
  const idx = (code) => (order.indexOf(code) >= 0 ? order.indexOf(code) : order.length);

  const echartOption = useMemo(() => {
    if (!series.length || series.length < 2) return null;
    const isIndexed = chartMode === "indexed";
    return {
      tooltip: {
        trigger: "axis",
        valueFormatter: (val) =>
          val == null ? "No data" : isIndexed ? `${Number(val).toFixed(1)}%` : displayMoney(val, { exact: true }),
      },
      legend: { top: 0, type: "scroll", icon: "roundRect", itemWidth: 14, itemHeight: 4 },
      grid: { left: 8, right: 18, top: 40, bottom: 8, containLabel: true },
      xAxis: {
        type: "category",
        boundaryGap: labels.length === 1,
        data: labels,
        axisLabel: { hideOverlap: true },
      },
      yAxis: {
        type: "value",
        axisLabel: {
          formatter: (v) => (isIndexed ? `${v}%` : `₱${compact(v)}`),
        },
      },
      series: series.map((s) => {
        const peak = s.max > 0 ? s.max : 1;
        return {
          name: names[s.org_code] || s.org_code,
          type: "line",
          // Straight lines: a smoothed curve overshoots below the real values. The colour follows the organization
          // order, the same colour the organization has on every other chart.
          smooth: false,
          colorIndex: idx(s.org_code),
          showSymbol: labels.length <= 40,
          symbolSize: 5,
          connectNulls: false,
          data: s.points.map((v) => (v == null ? null : isIndexed ? Number(((v / peak) * 100).toFixed(1)) : v)),
        };
      }),
    };
  }, [series, labels, names, chartMode]);

  if (!series.length) return <p className="muted small">No sales data in this period.</p>;
  return (
    <>
      <div className="olap-row mb-3" style={{ gap: "6px", flexWrap: "wrap" }} role="group" aria-label="Chart options">
        {series.length > 1 ? (
          <>
            <button type="button" className={chartMode === "shared" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setChartMode("shared")}>
              Pesos
            </button>
            <button type="button" className={chartMode === "indexed" ? "olap-small-btn" : "ghost olap-small-btn"} onClick={() => setChartMode("indexed")}>
              % of each organization's best {unit}
            </button>
          </>
        ) : null}
        <GrainPicker value={grainChoice} onChange={setGrainChoice} resolved={grain} />
      </div>

      {series.length > 1 && echartOption ? (
        <>
          <EChartBox option={echartOption} height={300} ariaLabel={`Net sales by ${unit} comparison chart`} />
          {series.some((s) => s.throughDay) ? (
            <p className="fine-print" style={{ margin: ".5rem 0 0" }}>
              {series
                .filter((s) => s.throughDay)
                .map((s) => `${names[s.org_code] || s.org_code}: no data synced after ${shortDay(s.throughDay)}`)
                .join(" · ")}
              . The line stops there instead of dropping to zero.
            </p>
          ) : null}
        </>
      ) : (
        <div className="multiples">
          {series.map((s) => (
            <StorePanel
              key={s.org_code}
              s={s}
              labels={labels}
              grain={grain}
              index={idx(s.org_code)}
              name={names[s.org_code] || s.org_code}
              wide={wide}
              average={average && grain === "day"}
            />
          ))}
        </div>
      )}
      <details className="chart-values">
        <summary>View exact values by {unit}</summary>
        <div className="table-wrap" role="region" aria-label={`Net sales by ${unit} and organization`} tabIndex={0}>
          <table>
            <thead>
              <tr>
                <th scope="col">{unit[0].toUpperCase() + unit.slice(1)}</th>
                {series.map((s) => (
                  <th key={s.org_code} scope="col" className="r">
                    {names[s.org_code] || s.org_code}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {keys
                .map((k, i) => (
                  <tr key={k}>
                    <th scope="row">{grain === "day" ? dayLabel(k) : labels[i]}</th>
                    {series.map((s) => (
                      <td key={s.org_code} className="r">
                        {s.points[i] == null ? "No data" : displayMoney(s.points[i], { exact: true })}
                      </td>
                    ))}
                  </tr>
                ))
                .reverse()}
            </tbody>
          </table>
        </div>
      </details>
    </>
  );
}

const OUTCOMES = [
  { key: "succeeded", label: "Succeeded", cls: "series-2" },
  { key: "partial", label: "Some records held", cls: "series-warn" },
  { key: "failed", label: "Failed", cls: "series-bad" },
  { key: "cancelled", label: "Cancelled", cls: "series-other" },
];

// Completed sync runs per day, stacked by outcome; running ones are left out (specification, module 06).
export function RunOutcomesChart({ daily }) {
  const W = 760;
  const H = 200;
  const left = 34;
  const right = 6;
  const top = 8;
  const bottom = 22;
  const { top: yTop, ticks } = niceAxis(Math.max(1, ...daily.map((d) => d.total)), 3);
  const slot = (W - left - right) / daily.length;
  const bw = Math.max(4, Math.min(26, slot * 0.6));
  const h = (v) => ((H - top - bottom) * v) / yTop;
  const y = (v) => H - bottom - h(v);
  const labelEvery = Math.max(1, Math.ceil(daily.length / 7));
  return (
    <>
      <div className="legend">
        {OUTCOMES.map((o) => (
          <span key={o.key} className={o.cls}>
            <i aria-hidden="true" />
            {o.label}
          </span>
        ))}
      </div>
      <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Completed sync runs per day by outcome" className="chart">
        {ticks.map((t) => (
          <g key={t}>
            <line className="grid" x1={left} x2={W - right} y1={y(t)} y2={y(t)} />
            <text className="axis" x={left - 6} y={y(t) + 4} textAnchor="end">
              {t}
            </text>
          </g>
        ))}
        {daily.map((d, i) => {
          const x0 = left + i * slot + (slot - bw) / 2;
          let cursor = H - bottom;
          return (
            <g key={d.date}>
              <title>{`${dayLabel(d.date)}: ${OUTCOMES.map((o) => `${d[o.key]} ${o.label.toLowerCase()}`).join(", ")}`}</title>
              {OUTCOMES.map((o) => {
                if (!d[o.key]) return null;
                const hh = h(d[o.key]);
                cursor -= hh;
                return <rect key={o.key} className={o.cls} x={x0} y={cursor} width={bw} height={hh} rx="2" fill="var(--series-color)" />;
              })}
              {i % labelEvery === 0 || i === daily.length - 1 ? (
                <text x={x0 + bw / 2} y={H - 6} textAnchor="middle" className="axis">
                  {shortDay(d.date)}
                </text>
              ) : null}
            </g>
          );
        })}
      </svg>
      <p className="muted small">Completed sync runs per day. Runs still in progress are not counted.</p>
    </>
  );
}
