"use client";

import { useEffect, useMemo, useState } from "react";
import { getSupabase } from "../lib/supabase";
import { ORGS, loadOrgData } from "../lib/data";
import { summarize } from "../lib/summary";
import { compact, dayLabel, money, monthLabel, monthShort, pct, signedPct } from "../lib/format";

function Kpi({ label, value, note, tone }) {
  return (
    <div className="kpi">
      <div className="kpi-label">{label}</div>
      <div className="kpi-value">{value}</div>
      {note ? <div className={`kpi-note ${tone || ""}`}>{note}</div> : null}
    </div>
  );
}

function MonthlyChart({ months }) {
  const W = 720;
  const H = 240;
  const top = 12;
  const bottom = 28;
  const max = Math.max(1, ...months.flatMap((m) => [m.sales, m.target || 0]));
  const slot = W / months.length;
  const bw = slot * 0.56;
  const y = (v) => top + (H - top - bottom) * (1 - v / max);
  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Monthly net sales against target" className="chart">
      {[0, 0.5, 1].map((f) => (
        <g key={f}>
          <line x1="0" x2={W} y1={y(max * f)} y2={y(max * f)} className="grid" />
          <text x="2" y={y(max * f) - 3} className="axis">
            {compact(max * f)}
          </text>
        </g>
      ))}
      {months.map((m, i) => {
        const x = i * slot + (slot - bw) / 2;
        return (
          <g key={m.month}>
            <rect x={x} y={y(m.sales)} width={bw} height={H - bottom - y(m.sales)} className="bar" rx="2">
              <title>{`${monthLabel(m.month)}: ${money(m.sales)}`}</title>
            </rect>
            {m.target ? (
              <line x1={x - 4} x2={x + bw + 4} y1={y(m.target)} y2={y(m.target)} className="target">
                <title>{`Target: ${money(m.target)}`}</title>
              </line>
            ) : null}
            <text x={x + bw / 2} y={H - 8} textAnchor="middle" className="axis">
              {monthShort(m.month)}
            </text>
          </g>
        );
      })}
    </svg>
  );
}

function Sparkline({ daily }) {
  const W = 720;
  const H = 70;
  const max = Math.max(1, ...daily.map((d) => d.sales));
  const pts = daily
    .map((d, i) => `${(i / Math.max(1, daily.length - 1)) * W},${H - 4 - (H - 8) * (d.sales / max)}`)
    .join(" ");
  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Daily net sales, last 60 days" className="chart spark">
      <polyline points={pts} className="line" />
    </svg>
  );
}

export default function OrgDashboard({ session }) {
  const org = session.user?.app_metadata?.org;
  const valid = ORGS.includes(org);
  const [state, setState] = useState({ status: "loading", data: null, error: "" });

  useEffect(() => {
    if (!valid) return;
    let cancelled = false;
    setState({ status: "loading", data: null, error: "" });
    loadOrgData(getSupabase(), org)
      .then((raw) => {
        if (!cancelled) setState({ status: "ready", data: raw, error: "" });
      })
      .catch((e) => {
        if (!cancelled) setState({ status: "error", data: null, error: e.message });
      });
    return () => {
      cancelled = true;
    };
  }, [org, valid]);

  const s = useMemo(() => (state.data ? summarize(state.data) : null), [state.data]);

  const signOut = () => getSupabase().auth.signOut();

  return (
    <main className="wrap">
      <header className="top">
        <div>
          <h1>OmniSpace</h1>
          <p className="muted">
            {valid ? (
              <>
                Organization <strong>{org.toUpperCase()}</strong>
                {s ? <> · data through {dayLabel(s.latestDate)}</> : null}
              </>
            ) : (
              "No organization linked to this account"
            )}
          </p>
        </div>
        <button className="ghost" onClick={signOut}>
          Sign out
        </button>
      </header>

      {!valid ? (
        <p className="error">
          This account is not linked to an organization (app_metadata.org). Sign in with an organization account.
        </p>
      ) : null}
      {valid && state.status === "loading" ? <p className="muted">Loading dashboard…</p> : null}
      {valid && state.status === "error" ? <p className="error">Could not load data: {state.error}</p> : null}
      {valid && state.status === "ready" && !s ? <p className="muted">No sales data yet.</p> : null}

      {s ? (
        <>
          <section className="kpis">
            <Kpi
              label="Net sales, last 30 days"
              value={money(s.last30)}
              note={`${signedPct(s.change)} vs previous 30 days`}
              tone={s.change == null ? "" : s.change >= 0 ? "good" : "bad"}
            />
            <Kpi
              label={`${monthLabel(s.latestMonth)} to date`}
              value={money(s.mtd)}
              note={s.target ? `${pct(s.attainment)} of ${money(s.target)} target` : "No target set"}
              tone={s.attainment == null ? "" : s.attainment >= 1 ? "good" : ""}
            />
            <Kpi label={`Expenses, ${monthLabel(s.latestMonth)}`} value={money(s.expensesMonth)} />
            <Kpi label={`Refunds, ${monthLabel(s.latestMonth)}`} value={money(s.refundsMonth)} />
            <Kpi
              label="Low stock items"
              value={String(s.stock.lowCount)}
              note={s.stock.date ? `of ${s.stock.total} · snapshot ${dayLabel(s.stock.date)}` : "No snapshot"}
              tone={s.stock.lowCount ? "bad" : "good"}
            />
          </section>

          <section className="card">
            <h2>Net sales vs target by month</h2>
            <MonthlyChart months={s.months} />
            <p className="muted small">Bars are net sales (completed orders). Lines mark the monthly target.</p>
          </section>

          <section className="card">
            <h2>Daily net sales, last 60 days</h2>
            <Sparkline daily={s.daily} />
          </section>

          <section className="card">
            <h2>Monthly summary</h2>
            <div className="scroll">
              <table>
                <thead>
                  <tr>
                    <th>Month</th>
                    <th className="r">Net sales</th>
                    <th className="r">Target</th>
                    <th className="r">Attainment</th>
                    <th className="r">Expenses</th>
                    <th className="r">Refunds</th>
                  </tr>
                </thead>
                <tbody>
                  {[...s.months].reverse().map((m) => (
                    <tr key={m.month}>
                      <td>{monthLabel(m.month)}</td>
                      <td className="r">{money(m.sales)}</td>
                      <td className="r">{m.target ? money(m.target) : "–"}</td>
                      <td className="r">{pct(m.attainment)}</td>
                      <td className="r">{money(m.expenses)}</td>
                      <td className="r">{money(m.refunds)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <div className="two">
            <section className="card">
              <h2>Return reasons, last 90 days</h2>
              {s.reasons.length ? (
                <table>
                  <thead>
                    <tr>
                      <th>Reason</th>
                      <th className="r">Returns</th>
                      <th className="r">Refunded</th>
                    </tr>
                  </thead>
                  <tbody>
                    {s.reasons.map((r) => (
                      <tr key={r.reason}>
                        <td>{r.reason}</td>
                        <td className="r">{r.count}</td>
                        <td className="r">{money(r.amount)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <p className="muted">No returns in this period.</p>
              )}
            </section>

            <section className="card">
              <h2>Lowest stock</h2>
              {s.stock.items.length ? (
                <table>
                  <thead>
                    <tr>
                      <th>Product</th>
                      <th className="r">Available</th>
                      <th className="r">Reorder at</th>
                    </tr>
                  </thead>
                  <tbody>
                    {s.stock.items.map((p) => (
                      <tr key={p.id}>
                        <td>{p.name}</td>
                        <td className="r">{p.available}</td>
                        <td className="r">{p.reorder}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              ) : (
                <p className="muted">Nothing is at or below its reorder level.</p>
              )}
            </section>
          </div>
        </>
      ) : null}
    </main>
  );
}
