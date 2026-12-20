"use client";

// "Why did profit change?" (Enterprise BI specification 03 and 12, diagnostic level). Reads api.profit_bridge_v1 and
// draws the change in gross profit between two periods as a waterfall that reconciles to the cent, plus which groups
// (categories by default) drove it. Clicking a bar or a group opens the transactions behind it (drill-through).

import { useCallback, useEffect, useMemo, useState } from "react";
import { CheckCircle2, CircleAlert } from "lucide-react";
import EChart from "./EChart";
import DrillThroughDrawer from "./DrillThroughDrawer";
import { CardHead } from "./ui";
import { apiRpc, explainApiError } from "../lib/platform";
import { bridgeHeadline, bridgeReconciles, priorPeriod, waterfallRows } from "../lib/decision.js";
import { contributionOption, waterfallOption, waterfallSummary } from "../lib/chartOptions.js";
import { dayLabel, displayMoney, pctValue } from "../lib/format";

export const BRIDGE_GROUPS = [
  ["category", "Category"],
  ["subcategory", "Subcategory"],
  ["brand", "Brand"],
  ["channel", "Channel"],
  ["organization", "Organization"],
  ["product", "Product"],
];

const shortMoney = (v) => {
  const n = Number(v) || 0;
  const a = Math.abs(n);
  const s = a >= 1e6 ? `₱${(a / 1e6).toFixed(a >= 1e7 ? 0 : 1)}M` : a >= 1e3 ? `₱${(a / 1e3).toFixed(a >= 1e4 ? 0 : 1)}K` : `₱${a.toFixed(0)}`;
  return n < 0 ? `-${s}` : s;
};

export default function ProfitBridgePanel({ from, to, prevFrom, prevTo, orgCodes = null, filters = {}, groupBy: initialGroup = "category", title = "Why gross profit changed", compact = false }) {
  const prior = useMemo(() => (prevFrom && prevTo ? { prevFrom, prevTo } : priorPeriod(from, to)), [from, to, prevFrom, prevTo]);
  const [groupBy, setGroupBy] = useState(initialGroup);
  const [state, setState] = useState({ status: "loading" });
  const [drill, setDrill] = useState(null);
  const orgKey = (orgCodes || []).join(",");
  const filterKey = JSON.stringify(filters || {});

  useEffect(() => setGroupBy(initialGroup), [initialGroup]);

  useEffect(() => {
    let cancelled = false;
    setState((s) => ({ ...s, status: "loading" }));
    apiRpc("profit_bridge_v1", {
      p_from: from,
      p_to: to,
      p_prev_from: prior.prevFrom,
      p_prev_to: prior.prevTo,
      p_org_codes: orgKey ? orgKey.split(",") : null,
      p_group_by: groupBy,
      p_filters: JSON.parse(filterKey),
    })
      .then((data) => !cancelled && setState({ status: "ready", data }))
      .catch((error) => !cancelled && setState({ status: "error", error: explainApiError(error, "The profit bridge") }));
    return () => {
      cancelled = true;
    };
  }, [from, to, prior.prevFrom, prior.prevTo, orgKey, groupBy, filterKey]);

  const bridge = state.data;
  const rows = useMemo(() => waterfallRows(bridge), [bridge]);
  const waterfall = useCallback((palette) => waterfallOption(rows, { palette, money: shortMoney }), [rows]);
  const contribution = useCallback((palette) => contributionOption(bridge?.groups || [], { palette, money: shortMoney }), [bridge]);
  const topGroups = useMemo(() => contributionOption(bridge?.groups || [])._groups, [bridge]);
  const baseFilters = JSON.parse(filterKey);
  const orgs = orgKey ? orgKey.split(",") : null;

  const openDrill = (kind, extra = {}, label = "") =>
    setDrill({
      from,
      to,
      orgCodes: orgs,
      filters: { ...baseFilters, ...extra },
      kind,
      title: label ? `Transactions behind “${label}”` : "Transactions in this period",
    });

  const onWaterfall = (params) => {
    const r = rows[params.dataIndex];
    if (!r) return;
    if (r.key === "opening") setDrill({ from: prior.prevFrom, to: prior.prevTo, orgCodes: orgs, filters: baseFilters, kind: "sales", title: "Sales lines in the prior period" });
    else openDrill(r.key === "returns" ? "returns" : "sales", {}, r.label);
  };
  const onGroup = (params) => {
    const g = topGroups[params.dataIndex];
    if (g != null) openDrill("sales", { [groupBy]: [g] }, g);
  };

  const subtitle = `${dayLabel(from)} – ${dayLabel(to)} against ${dayLabel(prior.prevFrom)} – ${dayLabel(prior.prevTo)} · after returns · click a bar to see its transactions`;

  return (
    <section className="card bridge-card">
      <CardHead
        title={title}
        subtitle={subtitle}
        action={
          <label className="field inline-field">
            <span>Break down by</span>
            <select value={groupBy} onChange={(e) => setGroupBy(e.target.value)}>
              {BRIDGE_GROUPS.filter(([k]) => k !== "organization" || !orgs || orgs.length !== 1).map(([k, l]) => (
                <option key={k} value={k}>
                  {l}
                </option>
              ))}
            </select>
          </label>
        }
      />
      {state.status === "error" ? (
        <p className={state.error?.kind === "missing" ? "info-banner" : "form-error"} role="alert">
          {state.error?.text}
        </p>
      ) : null}
      {bridge ? (
        <>
          <p className="bridge-headline">{bridgeHeadline(bridge, displayMoney)}</p>
          <div className={compact ? "bridge-grid compact" : "bridge-grid"}>
            <div>
              <EChart option={waterfall} height={compact ? 260 : 320} label="Gross profit bridge" summary={waterfallSummary(rows, displayMoney)} onSelect={onWaterfall} />
              <div className="bridge-meta small">
                {bridgeReconciles(bridge) ? (
                  <span className="health-ok">
                    <CheckCircle2 size={14} aria-hidden="true" /> Steps add up exactly: {displayMoney(bridge.opening_gross_profit)} to {displayMoney(bridge.closing_gross_profit)}
                  </span>
                ) : (
                  <span className="error">
                    <CircleAlert size={14} aria-hidden="true" /> Steps do not add up; please report this.
                  </span>
                )}
                <span className="muted">
                  Margin {pctValue(bridge.totals?.prior?.gross_margin_pct)} → {pctValue(bridge.totals?.current?.gross_margin_pct)}
                </span>
                {bridge.cost_coverage_pct?.current != null && Number(bridge.cost_coverage_pct.current) < 100 ? (
                  <span className="health-warn">Only {pctValue(bridge.cost_coverage_pct.current)} of sales carry a cost; the rest is left out.</span>
                ) : null}
              </div>
            </div>
            <div>
              <h3 className="bridge-sub">Change by {BRIDGE_GROUPS.find(([k]) => k === groupBy)?.[1].toLowerCase()}</h3>
              {bridge.groups?.length ? (
                <EChart
                  option={contribution}
                  height={Math.max(180, Math.min(8, bridge.groups.length) * 34 + 24)}
                  label={`Change in gross profit by ${groupBy}`}
                  summary={(bridge.groups || [])
                    .slice(0, 8)
                    .map((g) => `${g.group}: ${g.change >= 0 ? "plus" : "minus"} ${displayMoney(Math.abs(g.change))}`)
                    .join("; ")}
                  onSelect={onGroup}
                />
              ) : (
                <p className="muted small">No sales in either period.</p>
              )}
            </div>
          </div>
          {!compact ? (
            <details className="bridge-table">
              <summary>Show the figures as a table</summary>
              <div className="table-wrap" tabIndex={0} role="region" aria-label="Gross profit by group">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">{BRIDGE_GROUPS.find(([k]) => k === groupBy)?.[1]}</th>
                      <th scope="col" className="r">Prior gross profit</th>
                      <th scope="col" className="r">This period</th>
                      <th scope="col" className="r">Change</th>
                      <th scope="col" className="r">Margin before</th>
                      <th scope="col" className="r">Margin now</th>
                      <th scope="col" className="r">Units now</th>
                    </tr>
                  </thead>
                  <tbody>
                    {bridge.groups.map((g) => (
                      <tr key={g.group}>
                        <th scope="row">
                          <button type="button" className="btn-link" onClick={() => openDrill("sales", { [groupBy]: [g.group] }, g.group)}>
                            {g.group}
                          </button>
                        </th>
                        <td className="r">{displayMoney(g.prior_gross_profit)}</td>
                        <td className="r">{displayMoney(g.current_gross_profit)}</td>
                        <td className={`r ${g.change < 0 ? "error" : ""}`}>{`${g.change >= 0 ? "+" : "−"}${displayMoney(Math.abs(g.change))}`}</td>
                        <td className="r">{pctValue(g.prior_margin_pct)}</td>
                        <td className="r">{pctValue(g.current_margin_pct)}</td>
                        <td className="r">{Number(g.current_units).toLocaleString("en-US")}</td>
                      </tr>
                    ))}
                  </tbody>
                  <tfoot>
                    <tr>
                      <th scope="row">Total</th>
                      <td className="r">{displayMoney(bridge.opening_gross_profit)}</td>
                      <td className="r">{displayMoney(bridge.closing_gross_profit)}</td>
                      <td className="r">{`${bridge.change >= 0 ? "+" : "−"}${displayMoney(Math.abs(bridge.change))}`}</td>
                      <td className="r">{pctValue(bridge.totals?.prior?.gross_margin_pct)}</td>
                      <td className="r">{pctValue(bridge.totals?.current?.gross_margin_pct)}</td>
                      <td className="r">{Number(bridge.totals?.current?.units || 0).toLocaleString("en-US")}</td>
                    </tr>
                  </tfoot>
                </table>
              </div>
            </details>
          ) : null}
        </>
      ) : state.status === "loading" ? (
        <p className="muted" aria-live="polite">
          Working out what moved gross profit…
        </p>
      ) : null}
      {drill ? <DrillThroughDrawer query={drill} onClose={() => setDrill(null)} /> : null}
    </section>
  );
}
