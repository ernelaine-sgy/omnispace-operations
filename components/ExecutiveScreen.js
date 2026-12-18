"use client";

// Executive View: one calm page that answers "how is the business doing, and can I trust these numbers?"
// Numbers and health rules come from lib/executive.js; this file only loads rows and draws them.

import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import { ArrowRight, CircleAlert, CircleCheck, CircleDashed } from "lucide-react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner, MissingSourceNotice, StatusBadge } from "./DataSourceBar";
import { apiCount, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { EXEC_RANGES, agoLabel, buildExecutiveView, execBounds } from "../lib/executive.js";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";
import { compact, countFmt, dateTimeLabel, dayLabel, displayMoney, pctValue } from "../lib/format";

// A read that the signed-in role may not be allowed to make: null means "not visible", never zero.
async function optional(promise) {
  try {
    return await promise;
  } catch {
    return null;
  }
}

function changeNote(value, days) {
  if (value == null) return { text: "No earlier period to compare", tone: "" };
  const pct = `${value >= 0 ? "+" : ""}${(value * 100).toFixed(1)}%`;
  return { text: `${pct} vs the ${days} days before`, tone: value >= 0 ? "good" : "bad" };
}

function Tile({ label, value, note, tone, hint }) {
  return (
    <div className="kpi" title={hint}>
      <div className="kpi-label">{label}</div>
      <div className="kpi-value">{value}</div>
      {note ? <div className={`kpi-note ${tone || ""}`}>{note}</div> : null}
    </div>
  );
}

const STATE_ICON = { healthy: CircleCheck, attention: CircleAlert, not_live: CircleDashed };
const STATE_PILL = { healthy: "succeeded", attention: "partial", not_live: "" };

function StoreRow({ s, isAdmin, now, currency }) {
  const Icon = STATE_ICON[s.state];
  const d = s.details;
  return (
    <details className={`exec-store ${s.state}`}>
      <summary>
        <Icon size={18} aria-hidden="true" className="exec-store-icon" />
        <span className="exec-store-name">
          <strong>{s.org_name}</strong>
          <span className="muted small">{s.org_code}</span>
        </span>
        <span className="exec-store-meta muted small">
          {s.state === "not_live"
            ? s.reasons[0]
            : `Data through ${s.lastDataDay ? dayLabel(s.lastDataDay) : "–"} · synced ${agoLabel(s.lastSuccessAt, now)}`}
        </span>
        <span className="exec-store-sales small">
          {s.sales ? (
            <>
              <strong>{displayMoney(s.sales.net_sales_php, { currency })}</strong>
              <span className="muted">{s.sales.share == null ? "" : `${Math.round(s.sales.share * 100)}% of sales`}</span>
            </>
          ) : (
            <span className="muted">No sales in period</span>
          )}
        </span>
        <StatusBadge value={STATE_PILL[s.state]} label={s.label} />
      </summary>
      <div className="exec-store-body">
        {s.state === "attention" ? (
          <ul className="exec-reasons">
            {s.reasons.map((r) => (
              <li key={r}>{r}</li>
            ))}
          </ul>
        ) : s.state === "healthy" ? (
          <p className="small">Everything checks out: recent sync, no held records and daily totals match the store.</p>
        ) : null}
        <div className="meta-strip small">
          {s.sales ? (
            <span>
              <span className="muted">Orders </span>
              {countFmt(s.sales.orders)}
              <span className="muted"> · gross margin </span>
              {pctValue(s.sales.gross_margin_pct)}
            </span>
          ) : null}
          <span>
            <span className="muted">Last good sync </span>
            {s.lastSuccessAt ? dateTimeLabel(s.lastSuccessAt) : "never"}
          </span>
          {d.connection ? (
            <span>
              <span className="muted">Connection </span>
              {d.connection.is_enabled ? d.connection.last_check_result || d.connection.status || "–" : "switched off"}
            </span>
          ) : null}
          <span>
            <span className="muted">Held for review </span>
            {d.openHeld == null ? "visible to admins" : countFmt(d.openHeld)}
          </span>
          <span>
            <span className="muted">Days not matching the store </span>
            {d.mismatches == null ? "visible to admins" : countFmt(d.mismatches.count)}
          </span>
        </div>
        <div className="exec-store-links">
          <Link className="btn-link" href={`/organizations?org=${encodeURIComponent(s.org_code)}`}>
            Open {s.org_code} in Organizations <ArrowRight size={14} aria-hidden="true" />
          </Link>
          {isAdmin ? (
            <Link className="btn-link" href="/data-integration">
              Syncs and held records <ArrowRight size={14} aria-hidden="true" />
            </Link>
          ) : null}
        </div>
      </div>
    </details>
  );
}

// Daily company net sales. Days with no data from any store are gaps (a small dot on the axis), never zero bars.
function TrendChart({ series, currency }) {
  const days = series.filter((d) => d.net_sales_php != null);
  if (!days.length) return <p className="muted small">No sales data in this period.</p>;
  const W = 760;
  const H = 180;
  const top = 12;
  const bottom = 24;
  const max = Math.max(1, ...days.map((d) => d.net_sales_php));
  const slot = W / series.length;
  const bw = Math.max(2, Math.min(24, slot * 0.65));
  const y = (v) => top + (H - top - bottom) * (1 - v / max);
  const labelEvery = Math.max(1, Math.ceil(series.length / 6));
  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Company daily net sales" className="chart">
      <line x1="0" x2={W} y1={y(max)} y2={y(max)} className="grid" />
      <text x="2" y={y(max) - 3} className="axis">
        {compact(max)}
      </text>
      <line x1="0" x2={W} y1={H - bottom} y2={H - bottom} className="grid" />
      {series.map((d, i) => {
        const x = i * slot + (slot - bw) / 2;
        return (
          <g key={d.date}>
            {d.net_sales_php == null ? (
              <circle cx={x + bw / 2} cy={H - bottom - 3} r="1.6" className="exec-gap">
                <title>{`${dayLabel(d.date)}: no data`}</title>
              </circle>
            ) : (
              <rect
                x={x}
                y={y(d.net_sales_php)}
                width={bw}
                height={Math.max(1, H - bottom - y(d.net_sales_php))}
                className="bar"
                rx="2"
              >
                <title>{`${dayLabel(d.date)}: ${displayMoney(d.net_sales_php, { currency, exact: true })}, ${d.orders} orders, ${d.stores} store${d.stores === 1 ? "" : "s"}`}</title>
              </rect>
            )}
            {i % labelEvery === 0 ? (
              <text x={x + bw / 2} y={H - 7} textAnchor="middle" className="axis">
                {d.date.slice(5)}
              </text>
            ) : null}
          </g>
        );
      })}
    </svg>
  );
}

const DEEPER = [
  { href: "/dashboard", label: "Dashboard", text: "Full company numbers, targets and channels", roles: "all" },
  { href: "/organizations", label: "Organizations", text: "One store in depth", roles: "all" },
  { href: "/bi-analytics", label: "BI Analytics", text: "Trends and comparisons", roles: "all" },
  { href: "/olap-explorer", label: "OLAP Explorer", text: "Ask your own questions and export", roles: "all" },
  { href: "/data-integration", label: "Data Integration", text: "Syncs, held records and daily checks", roles: "admin" },
];

async function loadLive(bounds, isAdmin) {
  const [organizations, connections, checkpoints, dailyKpis] = await Promise.all([
    apiSelect("v_organizations", { order: "org_key", ascending: true }),
    apiSelect("v_org_connections", { order: "org_key", ascending: true }),
    apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
    apiSelect("v_daily_kpis", {
      order: "full_date",
      ascending: true,
      limit: 5000,
      filters: [
        { op: "gte", col: "full_date", val: bounds.prevFrom },
        { op: "lte", col: "full_date", val: bounds.to },
      ],
    }),
  ]);
  const codes = organizations.map((o) => o.org_code);
  const [batches, reconciliation, newest, held] = await Promise.all([
    optional(apiSelect("v_sync_batches", { order: "queued_at", ascending: false, limit: 300 })),
    optional(
      apiSelect("v_reconciliation", {
        order: "control_date",
        ascending: true,
        limit: 2000,
        filters: [{ op: "eq", col: "status", val: "mismatch" }],
      }),
    ),
    Promise.all(
      codes.map((code) =>
        optional(
          apiSelect("v_daily_kpis", {
            order: "full_date",
            ascending: false,
            limit: 1,
            filters: [{ op: "eq", col: "org_code", val: code }],
          }),
        ),
      ),
    ),
    // Held records are an admin screen; executives see "visible to admins" instead of a number.
    isAdmin
      ? Promise.all(
          codes.map((code) =>
            optional(
              apiCount("v_quarantine", [
                { op: "eq", col: "status", val: "open" },
                { op: "eq", col: "org_code", val: code },
              ]),
            ),
          ),
        )
      : null,
  ]);
  const lastDataDay = {};
  codes.forEach((code, i) => {
    const row = newest[i]?.[0];
    if (row) lastDataDay[code] = row.full_date;
  });
  let heldByOrg = null;
  if (held && held.every((n) => n != null)) {
    heldByOrg = Object.fromEntries(codes.map((code, i) => [code, held[i]]));
  }
  return { organizations, connections, checkpoints, dailyKpis, batches, reconciliation, lastDataDay, heldByOrg };
}

function loadDemo(today, isAdmin) {
  const demo = createDemoStore(today);
  const heldByOrg = {};
  for (const q of demo.quarantine || []) if (q.status === "open") heldByOrg[q.org_code] = (heldByOrg[q.org_code] || 0) + 1;
  return {
    organizations: demo.organizations,
    connections: demo.connections,
    checkpoints: demo.checkpoints,
    dailyKpis: demo.dailyKpis,
    batches: demo.batches,
    reconciliation: isAdmin ? demo.reconciliation : null,
    heldByOrg: isAdmin ? heldByOrg : null,
  };
}

export default function ExecutiveScreen() {
  const { role } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [currency, setCurrency] = useState("PHP");
  const [rangeKey, setRangeKey] = useState("30d");
  const [state, setState] = useState({ status: "loading", data: null, error: null, at: null });
  const bounds = useMemo(() => execBounds(rangeKey, today), [rangeKey, today]);

  useEffect(() => {
    let cancelled = false;
    async function load() {
      setState((s) => ({ ...s, status: "loading", error: null }));
      try {
        const data = source === "demo" ? loadDemo(today, isAdmin) : await loadLive(bounds, isAdmin);
        if (!cancelled) setState({ status: "ready", data, error: null, at: new Date() });
      } catch (err) {
        if (!cancelled) setState({ status: "error", data: null, error: explainApiError(err, "The Executive View"), at: null });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds, isAdmin]);

  const view = useMemo(
    () => (state.data ? buildExecutiveView(state.data, { bounds, today, now: state.at || new Date() }) : null),
    [state.data, state.at, bounds, today],
  );

  const k = view?.kpis.current;
  const ch = view?.kpis.change;
  const net = changeNote(ch?.net_sales_php, bounds.days);
  const ord = changeNote(ch?.orders, bounds.days);
  const aov = changeNote(ch?.avg_order_value_php, bounds.days);
  const deeper = DEEPER.filter((l) => l.roles === "all" || isAdmin);

  return (
    <div className="exec">
      <PageHeader title="Executive View" subtitle="How the business is doing, and whether the numbers can be trusted." />
      {source === "demo" ? <DemoBanner /> : null}

      <div className="exec-toolbar">
        <div className="olap-seg" role="radiogroup" aria-label="Period">
          {EXEC_RANGES.map((r) => (
            <button
              key={r.key}
              type="button"
              role="radio"
              aria-checked={rangeKey === r.key}
              className={rangeKey === r.key ? "on" : ""}
              onClick={() => setRangeKey(r.key)}
            >
              {r.label}
            </button>
          ))}
        </div>
        <DataSourceBar source={source} setSource={setSource} currency={currency} setCurrency={setCurrency} note="" />
        <span className="muted small exec-asof">
          {state.at ? `As of ${dateTimeLabel(state.at.toISOString())} (Manila)` : "Loading…"}
        </span>
      </div>

      {state.status === "error" ? (
        <MissingSourceNotice
          message={state.error?.text}
          onUseDemo={DEMO_ENABLED ? () => setSource("demo") : undefined}
        />
      ) : null}

      {view ? (
        <>
          <section className={`card exec-headline ${view.headline.tone}`} aria-live="polite">
            <p className="exec-headline-text">{view.headline.text}</p>
            <p className="muted small">
              Warehouse: <strong>{view.freshness.label}</strong>
              {view.freshness.at ? ` · newest sync ${agoLabel(view.freshness.at, state.at || new Date())}` : ""}
              {" · syncs run about every 2 hours"}
            </p>
          </section>

          <div className="kpis">
            <Tile
              label={`Net sales, last ${bounds.days} days`}
              value={displayMoney(k.net_sales_php, { currency })}
              note={net.text}
              tone={net.tone}
              hint="Sales after discounts, before tax and shipping. Returns are shown separately, not taken off."
            />
            <Tile label="Transactions" value={countFmt(k.orders)} note={ord.text} tone={ord.tone} hint="Completed orders." />
            <Tile
              label="Average basket"
              value={k.avg_order_value_php == null ? "–" : displayMoney(k.avg_order_value_php, { currency })}
              note={aov.text}
              tone={aov.tone}
              hint="Net sales divided by orders."
            />
            <Tile
              label="Gross margin"
              value={pctValue(k.gross_margin_pct)}
              note={
                k.gross_margin_pct == null
                  ? "These stores don't send product costs yet"
                  : `${displayMoney(k.gross_profit_php, { currency })} gross profit, on the ${pctValue(k.cost_coverage_pct, 0)} of sales that have a cost`
              }
              hint="Profit after product cost, as a share of the sales that have a cost."
            />
          </div>
          {view.kpis.notCompared.length && view.kpis.compared.length ? (
            <p className="muted small exec-fair">
              Changes compare {view.kpis.compared.join(" and ")} only. {view.kpis.notCompared.join(" and ")}{" "}
              {view.kpis.notCompared.length === 1 ? "has" : "have"} sales in only one of the two periods.
            </p>
          ) : null}

          <section className="card">
            <div className="section-head">
              <h2>Stores</h2>
              <span className="muted small">Sales for the period · tap a store for details</span>
            </div>
            <div className="exec-stores">
              {view.health.map((s) => (
                <StoreRow key={s.org_code} s={s} isAdmin={isAdmin} now={state.at || new Date()} currency={currency} />
              ))}
            </div>
          </section>

          <div className="two exec-two">
            <section className="card">
              <div className="section-head">
                <h2>Daily net sales</h2>
                <span className="muted small">Dots are days with no data</span>
              </div>
              <TrendChart series={view.series} currency={currency} />
            </section>
            <section className="card">
              <div className="section-head">
                <h2>Go deeper</h2>
              </div>
              <ul className="exec-links">
                {deeper.map((l) => (
                  <li key={l.href}>
                    <Link className="btn-link" href={l.href}>
                      {l.label} <ArrowRight size={14} aria-hidden="true" />
                    </Link>
                    <span className="muted small">{l.text}</span>
                  </li>
                ))}
              </ul>
            </section>
          </div>
        </>
      ) : state.status === "loading" ? (
        <p className="muted">Loading…</p>
      ) : null}
    </div>
  );
}
