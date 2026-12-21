"use client";

// Building blocks drawn exactly like the owner's portal design (enterprise.css): page title, period strip, KPI card,
// card head, metric list, breakdown bars, badge and donut. Screens pass real values; these files hold no data.

import Link from "next/link";
import { Clock } from "lucide-react";
import { GRAINS, PERIOD_OPTIONS, grainNoun, yearChoices } from "../lib/periods.js";
import { addDays } from "../lib/olap.js";

export function PageTitle({ title, subtitle, actions }) {
  return (
    <div className="page-title">
      <div>
        <h1>{title}</h1>
        {subtitle ? <p>{subtitle}</p> : null}
      </div>
      {actions ? <div className="page-actions">{actions}</div> : null}
    </div>
  );
}

export function PeriodStrip({ title, note, status, children }) {
  return (
    <div className="period-strip">
      <div className="period-context">
        <span className="period-icon" aria-hidden="true">
          <Clock size={18} />
        </span>
        <div>
          <strong>{title}</strong>
          {note ? <p>{note}</p> : null}
        </div>
      </div>
      {status ? <div className="period-status">{status}</div> : null}
      {children}
    </div>
  );
}

// Period choice as the portal's select: "Reporting period [Last 30 days]". Every screen offers the same periods
// (lib/periods.js): rolling windows, this or last month and year, one day, any month, any year, all time and custom
// dates. The second control appears only for the options that need one. Dates after yesterday cannot be picked.
const MONTH_NAMES = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

export function PeriodPicker({ value, onChange, pick = {}, onPickChange = null, today, options = PERIOD_OPTIONS, label = "Reporting period" }) {
  const yesterday = today ? addDays(today, -1) : undefined;
  const years = today ? yearChoices(today) : [];
  const set = (patch) => onPickChange && onPickChange({ ...pick, ...patch });
  const chosen = options.find((o) => o.key === value);
  const month = pick.month || (yesterday ? yesterday.slice(0, 7) : "");
  const [mYear, mNum] = month ? month.split("-") : ["", ""];
  return (
    <div className="olap-row period-picker" style={{ gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
      <label className="field">
        <span>{label}</span>
        <select value={value} onChange={(e) => onChange(e.target.value)}>
          {options
            .filter((o) => !o.pick || onPickChange)
            .map((o) => (
              <option key={o.key} value={o.key}>
                {o.label}
              </option>
            ))}
        </select>
      </label>
      {onPickChange && chosen?.pick === "day" ? (
        <label className="field">
          <span>Day</span>
          <input type="date" value={pick.day || yesterday || ""} max={yesterday} onChange={(e) => e.target.value && set({ day: e.target.value })} />
        </label>
      ) : null}
      {onPickChange && chosen?.pick === "month" ? (
        <>
          <label className="field">
            <span>Month</span>
            <select value={mNum} onChange={(e) => set({ month: `${mYear}-${e.target.value}` })}>
              {MONTH_NAMES.map((n, i) => {
                const mm = String(i + 1).padStart(2, "0");
                return (
                  <option key={mm} value={mm} disabled={yesterday ? `${mYear}-${mm}-01` > yesterday : false}>
                    {n}
                  </option>
                );
              })}
            </select>
          </label>
          <label className="field">
            <span>Year</span>
            <select
              value={mYear}
              onChange={(e) => {
                const y = e.target.value;
                // A month that has not started in the chosen year moves back to the newest month that has.
                const next = yesterday && `${y}-${mNum}-01` > yesterday ? yesterday.slice(0, 7) : `${y}-${mNum}`;
                set({ month: next });
              }}
            >
              {years.map((y) => (
                <option key={y} value={y}>
                  {y}
                </option>
              ))}
            </select>
          </label>
        </>
      ) : null}
      {onPickChange && chosen?.pick === "year" ? (
        <label className="field">
          <span>Year</span>
          <select value={pick.year || years[0] || ""} onChange={(e) => set({ year: e.target.value })}>
            {years.map((y) => (
              <option key={y} value={y}>
                {y}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {onPickChange && chosen?.pick === "range" ? (
        <>
          <label className="field">
            <span>From</span>
            <input type="date" value={pick.from || ""} max={pick.to || yesterday} onChange={(e) => set({ from: e.target.value })} />
          </label>
          <label className="field">
            <span>To</span>
            <input type="date" value={pick.to || ""} min={pick.from || undefined} max={yesterday} onChange={(e) => set({ to: e.target.value })} />
          </label>
        </>
      ) : null}
    </div>
  );
}

// How a trend is drawn: by day, week, month, quarter or year ("Auto" picks from the period's length).
export function GrainPicker({ value, onChange, resolved, label = "Show by" }) {
  return (
    <label className="grain-picker">
      <span className="sr-only">{label}</span>
      <select aria-label={label} value={value} onChange={(e) => onChange(e.target.value)}>
        {GRAINS.map((g) => (
          <option key={g.key} value={g.key}>
            {g.key === "auto" && resolved ? `Auto (by ${grainNoun(resolved)})` : `By ${g.label.toLowerCase()}`}
          </option>
        ))}
      </select>
    </label>
  );
}

export function Badge({ tone = "neutral", children, title }) {
  return (
    <span className={`badge badge-${tone}`} title={title}>
      <span className="badge-dot" />
      {children}
    </span>
  );
}

// badge: { tone, text } (a target status); onOpen: shows a Details button that opens the KPI's detail panel.
export function Kpi({ label, value, note, noteTone, icon: Icon, tone = "", hint, action, badge, onOpen }) {
  const long = String(value ?? "").length > 12;
  return (
    <section className="card kpi" title={hint}>
      <div className="kpi-label">
        <span>{label}</span>
        {Icon ? (
          <div className={`kpi-icon ${tone}`} aria-hidden="true">
            <Icon size={18} strokeWidth={1.8} />
          </div>
        ) : null}
      </div>
      <div className="kpi-main">
        <strong className={long ? "kpi-value-long" : undefined}>{value}</strong>
        {note ? <small className={noteTone || undefined}>{note}</small> : null}
        {badge ? (
          <span className="mt-2">
            <Badge tone={badge.tone} title={badge.title}>{badge.text}</Badge>
          </span>
        ) : null}
      </div>
      {onOpen ? (
        <div className="mt-2">
          <button type="button" className="btn btn-ghost" onClick={onOpen} aria-label={`${label}: details`}>
            Details
          </button>
        </div>
      ) : null}
      {action ? (
        <div className="mt-2">
          <Link className="btn btn-ghost" href={action.href}>
            {action.label}
          </Link>
        </div>
      ) : null}
    </section>
  );
}

export function CardHead({ title, subtitle, action }) {
  return (
    <div className="card-head">
      <div>
        <h2>{title}</h2>
        {subtitle ? <p>{subtitle}</p> : null}
      </div>
      {action || null}
    </div>
  );
}

export function MetricList({ rows }) {
  return (
    <dl className="metric-list">
      {rows.map(([label, value], i) => (
        <div key={`${label}-${i}`}>
          <dt>{label}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

// Horizontal bars: one row per item, value on the right, a share line under the bar.
// rows: [{ key, label, value, display, detail, tone, share, shareOf }]; `share` (0–1) is printed when given, as a share
// of `shareOf` (default "net sales"; say "sales before returns" when the rows come from sale lines).
// Bars are scaled to `scaleMax` (default: the largest value) so the longest bar is the biggest item.
export function Breakdown({ rows, scaleMax, empty = "Nothing to show for this period." }) {
  if (!rows.length) return <p className="muted small">{empty}</p>;
  const max = scaleMax ?? Math.max(0, ...rows.map((r) => r.value || 0));
  return (
    <ul className="breakdown">
      {rows.map((r) => (
        <li key={r.key}>
          <div className="breakdown-top">
            <strong>{r.label}</strong>
            <span>{r.display ?? r.value}</span>
          </div>
          <div className={`breakdown-track ${r.goal != null ? "target" : ""}`} style={r.goal != null ? { "--goal": `${r.goal}%` } : undefined} aria-hidden="true">
            <i className={r.tone || "series-2"} style={{ width: `${max > 0 ? Math.max(0, Math.min(100, ((r.value || 0) / max) * 100)) : 0}%` }} />
          </div>
          {r.detail || r.share != null ? (
            <div className="breakdown-meta">
              {r.detail ? <span>{r.detail}</span> : <span />}
              {r.share != null ? <span className="breakdown-share">{(r.share * 100).toFixed(1)}% of {r.shareOf || "net sales"}</span> : null}
            </div>
          ) : null}
        </li>
      ))}
    </ul>
  );
}

// Share of a whole as a ring, with the total in the middle (portal "Sales contribution").
export function Donut({ parts, center, label }) {
  const total = parts.reduce((a, p) => a + Math.max(0, p.value), 0);
  let start = 0;
  return (
    <div className="donut" role="img" aria-label={label}>
      <svg viewBox="0 0 100 100" aria-hidden="true">
        <circle cx="50" cy="50" r="42" fill="none" stroke="var(--line)" strokeWidth="12" />
        {total > 0
          ? parts.map((p) => {
              const share = (Math.max(0, p.value) / total) * 100;
              const offset = start;
              start += share;
              return share > 0 ? (
                <circle
                  key={p.key}
                  className={p.tone}
                  cx="50"
                  cy="50"
                  r="42"
                  pathLength="100"
                  stroke="var(--series-color)"
                  strokeWidth="12"
                  strokeDasharray={`${share} ${100 - share}`}
                  strokeDashoffset={-offset}
                  fill="none"
                />
              ) : null;
            })
          : null}
      </svg>
      <strong>{center}</strong>
    </div>
  );
}

// Company colours, in registry order: the portal's chart series (violet, indigo, blue, cyan). Never green or red
// for a company, so a company never reads as good or bad.
export const seriesClass = (index) => `series-${(index % 4) + 1}`;

// Monthly targets as bars with a 100% goal mark. Months still running show attainment so far and the pace for the
// days that have data; months with no data say so instead of 0%.
// rows: [{ key, label, t (v_target_vs_actual row), status (targetStatus result), money (formatter) }]
export function TargetBars({ rows, empty = "No monthly targets are set." }) {
  if (!rows.length) return <p className="muted small">{empty}</p>;
  const top = Math.max(1.2, ...rows.map((r) => r.status.attainment || 0));
  return (
    <Breakdown
      scaleMax={top}
      rows={rows.map((r) => {
        const s = r.status;
        const pct = (v) => `${(v * 100).toFixed(1)}%`;
        let display;
        let detail;
        let tone;
        if (s.state === "no_data") {
          display = "No sales data yet";
          detail = `Target ${r.money(r.t.target_amount_php)}`;
          tone = "series-other";
        } else if (s.state === "in_progress") {
          display = `${pct(s.attainment)} so far`;
          detail = `In progress: ${s.daysCovered} of ${s.daysInMonth} days have data · on pace for ${pct(s.pace)} · target ${r.money(r.t.target_amount_php)}`;
          tone = s.pace >= 1 ? "series-good" : "series-warn";
        } else {
          display = pct(s.attainment);
          detail = `${r.money(r.t.actual)} of ${r.money(r.t.target_amount_php)}`;
          tone = s.attainment >= 1 ? "series-good" : "series-warn";
        }
        return { key: r.key, label: r.label, value: Math.max(0, s.attainment || 0), display, detail, tone, goal: (1 / top) * 100 };
      })}
    />
  );
}

// Current stock status as one stacked bar with a key (portal "Current stock status").
export function StockStatus({ counts }) {
  const bands = [
    { key: "in", label: "In stock (above reorder level)", cls: "series-good" },
    { key: "low", label: "Low stock", cls: "series-warn" },
    { key: "out", label: "Out of stock", cls: "series-bad" },
  ];
  const total = bands.reduce((a, b) => a + (counts[b.key] || 0), 0);
  if (!total) return <p className="muted small">No inventory snapshot has been sent yet.</p>;
  return (
    <>
      <p className="small">
        <strong className="tabular" style={{ fontSize: "1.125rem" }}>
          {total.toLocaleString("en-PH")}
        </strong>{" "}
        active products
      </p>
      <div className="stack-bar" aria-hidden="true">
        {bands.map((b) => (counts[b.key] ? <i key={b.key} className={b.cls} style={{ width: `${(counts[b.key] / total) * 100}%` }} /> : null))}
      </div>
      <ul className="stock-list">
        {bands.map((b) => (
          <li key={b.key} className={`stock-key ${b.cls}`}>
            <i aria-hidden="true" />
            <span>{b.label}</span>
            <strong className="tabular">{(counts[b.key] || 0).toLocaleString("en-PH")}</strong>
          </li>
        ))}
      </ul>
    </>
  );
}

// Month-to-date against target, one row per store (a bullet chart): the solid bar is net sales so far, the light
// bar is where the store lands at its current pace, and the dark mark is the target.
// rows: monthToDate() results; names: { org_code: name }; money: formatter.
export function MtdBars({ rows, names = {}, money }) {
  if (!rows.length) return <p className="muted small">No monthly targets are set for this month.</p>;
  const STATE = {
    on_track: ["success", "On track"],
    behind: ["warning", "Behind pace"],
    partial: ["warning", "Data incomplete"],
    no_data: ["neutral", "No data yet"],
  };
  return (
    <ul className="mtd">
      {rows.map((r) => {
        const top = Math.max(r.target, r.projected || 0, r.actual) * 1.08 || 1;
        const pct = (v) => `${Math.max(0, Math.min(100, (v / top) * 100))}%`;
        const [tone, label] = STATE[r.state];
        return (
          <li key={r.org_code}>
            <div className="mtd-top">
              <strong>{names[r.org_code] || r.org_code}</strong>
              <Badge tone={tone}>{r.state === "partial" && r.through ? `Data stops ${r.through.slice(8, 10).replace(/^0/, "")} ${MONTHS_SHORT[Number(r.through.slice(5, 7)) - 1]}` : label}</Badge>
            </div>
            <div className="mtd-track" aria-hidden="true">
              {r.projected != null ? <i className="mtd-projected" style={{ width: pct(r.projected) }} /> : null}
              <i className="mtd-actual" style={{ width: pct(r.actual) }} />
              <b className="mtd-target" style={{ left: pct(r.target) }} />
            </div>
            <p className="mtd-meta">
              {r.state === "no_data" ? (
                <>No sales data this month yet · target {money(r.target)}</>
              ) : (
                <>
                  <span>
                    {money(r.actual)} so far, {(r.attainmentSoFar * 100).toFixed(0)}% of {money(r.target)}
                  </span>
                  <span>
                    {r.state === "partial"
                      ? `Based on ${r.daysCovered} of ${r.daysElapsed} days`
                      : `Heading for ${(r.projectedAttainment * 100).toFixed(0)}% (${money(r.projected)})`}
                  </span>
                </>
              )}
            </p>
          </li>
        );
      })}
      <li className="mtd-key">
        <span>
          <i className="mtd-actual" /> So far
        </span>
        <span>
          <i className="mtd-projected" /> At current pace
        </span>
        <span>
          <b className="mtd-target" /> Target
        </span>
      </li>
    </ul>
  );
}

const MONTHS_SHORT = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
