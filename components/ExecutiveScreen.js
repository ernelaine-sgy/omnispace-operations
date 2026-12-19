"use client";

// Executive View: one calm page that answers "how is the business doing, and can I trust these numbers?"
// Numbers and health rules come from lib/executive.js; this file only loads rows and draws them.

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { ArrowRight, ChartLine, CircleAlert, CircleCheck, CircleDashed, Clock, Database, FileText, LayoutGrid, Percent, Table2, Undo2 } from "lucide-react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner, MissingSourceNotice, StatusBadge } from "./DataSourceBar";
import { apiCount, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { EXEC_RANGES, agoLabel, buildExecutiveView, execBounds } from "../lib/executive.js";
import { StoreTrendChart } from "./ExecCharts";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";
import { countFmt, dateTimeLabel, dayLabel, displayMoney, pctValue } from "../lib/format";

// A read that the signed-in role may not be allowed to make: null means "not visible", never zero.
async function optional(promise) {
  try {
    return await promise;
  } catch {
    return null;
  }
}

function greeting(name) {
  const h = Number(new Date().toLocaleString("en-US", { hour: "numeric", hour12: false, timeZone: "Asia/Manila" }));
  const part = h < 12 ? "morning" : h < 18 ? "afternoon" : "evening";
  const first = String(name || "").split(/[\s@]/)[0];
  return `Good ${part}${first ? `, ${first}` : ""}. Here's how the business did, up to yesterday.`;
}

function changeNote(value, days) {
  if (value == null) return { text: "No earlier period to compare", tone: "" };
  const pct = `${value >= 0 ? "+" : ""}${(value * 100).toFixed(1)}%`;
  return { text: `${pct} vs the ${days} days before`, tone: value >= 0 ? "good" : "bad" };
}

function Tile({ label, value, note, tone, hint, icon: Icon, iconTone = "", action }) {
  return (
    <div className="kpi" title={hint}>
      <div className="kpi-label">
        <span>{label}</span>
        {Icon ? (
          <span className={`kpi-icon ${iconTone}`} aria-hidden="true">
            <Icon size={18} strokeWidth={1.8} />
          </span>
        ) : null}
      </div>
      <div className="kpi-value">{value}</div>
      {note ? <div className={`kpi-note ${tone || ""}`}>{note}</div> : null}
      {action ? (
        <Link className="kpi-action" href={action.href}>
          {action.label}
        </Link>
      ) : null}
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
              {s.sales.gross_margin_pct == null ? "N/A" : pctValue(s.sales.gross_margin_pct)}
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

const DEEPER = [
  { href: "/dashboard", label: "Dashboard", text: "Full company numbers, targets and channels", roles: "all" },
  { href: "/organizations", label: "Organizations", text: "One store in depth", roles: "all" },
  { href: "/bi-analytics", label: "BI Analytics", text: "Trends and comparisons", roles: "all" },
  { href: "/olap-explorer", label: "OLAP Explorer", text: "Ask your own questions and export", roles: "all" },
  { href: "/admin/dashboard", label: "System Dashboard", text: "Sync runs, freshness and open issues", roles: "admin" },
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
  const { role, displayName } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [currency, setCurrency] = useState("PHP");
  const [rangeKey, setRangeKey] = useState("30d");
  const [state, setState] = useState({ status: "loading", data: null, error: null, at: null });
  const bounds = useMemo(() => execBounds(rangeKey, today), [rangeKey, today]);

  // Re-read when a store pushes a change (lib/live.js); such a re-read keeps the page as it is until new data arrives.
  const liveTick = useLiveTick({ enabled: source !== "demo" });
  const lastLiveTick = useRef(liveTick);
  useEffect(() => {
    const quiet = lastLiveTick.current !== liveTick;
    lastLiveTick.current = liveTick;
    let cancelled = false;
    async function load() {
      if (!quiet) setState((s) => ({ ...s, status: "loading", error: null }));
      try {
        const data = source === "demo" ? loadDemo(today, isAdmin) : await loadLive(bounds, isAdmin);
        if (!cancelled) setState({ status: "ready", data, error: null, at: new Date() });
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "The Executive View"), at: null });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds, isAdmin, liveTick]);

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
      <div className="page-title">
        <PageHeader title="Executive View" subtitle={greeting(displayName)} />
        <div className="page-actions">
          <Link className="btn btn-secondary" href="/dashboard">
            <LayoutGrid size={16} aria-hidden="true" /> Dashboard
          </Link>
          <Link className="btn btn-primary" href="/olap-explorer">
            <Table2 size={16} aria-hidden="true" /> Explore OLAP
          </Link>
        </div>
      </div>
      {source === "demo" ? <DemoBanner /> : null}

      <div className="period-strip">
        <div className="period-context">
          <span className="period-icon" aria-hidden="true">
            <Clock size={18} />
          </span>
          <div>
            <strong>
              {dayLabel(bounds.from)} – {dayLabel(bounds.to)}
            </strong>
            <p className="small">
              Asia/Manila · complete days, today excluded
              {state.at ? ` · as of ${dateTimeLabel(state.at.toISOString())}` : ""}
            </p>
          </div>
        </div>
        <div className="period-controls">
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
        </div>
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

          <div className="exec-kpis">
            <Tile
              label={`Net sales, ${bounds.days} days`}
              value={displayMoney(k.net_sales_php, { currency })}
              note={net.text}
              tone={net.tone}
              hint="Sales after discounts, before tax and shipping. Returns are shown separately, not taken off."
              icon={ChartLine}
              action={{ href: "/bi-analytics", label: "Explore sales" }}
            />
            <Tile
              label="Transactions"
              value={countFmt(k.orders)}
              note={ord.text}
              tone={ord.tone}
              hint="Completed orders, each counted once."
              icon={FileText}
              action={{ href: "/olap-explorer", label: "Explore orders" }}
            />
            <Tile
              label="Average order value"
              value={k.avg_order_value_php == null ? "N/A" : displayMoney(k.avg_order_value_php, { currency })}
              note={aov.text}
              tone={aov.tone}
              hint="Net sales divided by completed orders."
              icon={Database}
              iconTone="purple"
              action={{ href: "/bi-analytics", label: "Explore sales" }}
            />
            <Tile
              label="Gross profit"
              value={k.gross_profit_php == null || !k.cost_coverage_pct ? "N/A" : displayMoney(k.gross_profit_php, { currency })}
              note={k.gross_profit_php == null || !k.cost_coverage_pct ? "No store sends product costs yet" : `Costed sales only: ${pctValue(k.cost_coverage_pct, 0)} of net sales`}
              hint="Net sales minus the recorded cost of what was sold, for sales that have a cost."
              icon={ChartLine}
              iconTone="teal"
              action={{ href: "/bi-analytics", label: "Explore finance" }}
            />
            <Tile
              label="Gross margin"
              value={k.gross_margin_pct == null ? "N/A" : pctValue(k.gross_margin_pct)}
              note={k.gross_margin_pct == null ? "Needs product costs" : "Gross profit ÷ costed sales"}
              hint="Worked out from totals, never by averaging the stores' margins."
              icon={Percent}
              iconTone="purple"
              action={{ href: "/bi-analytics", label: "Explore finance" }}
            />
            <Tile
              label="Returns"
              value={displayMoney(k.refund_php, { currency })}
              note={`${countFmt(k.returned_units)} units returned`}
              hint="Refunds in the period. Not taken off net sales until you decide the definition."
              icon={Undo2}
              iconTone="amber"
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
                <h2>Daily net sales by store</h2>
              </div>
              <StoreTrendChart byOrg={view.byOrg} currency={currency} />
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
