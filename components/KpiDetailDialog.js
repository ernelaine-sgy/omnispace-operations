"use client";

// The detail of one executive KPI: current and previous value, change, target, thresholds, what it means, possible
// causes and actions, each organization's value, the gross-to-revenue reconciliation and how complete the data is.
// Every number comes from lib/finance.js through lib/executive.js (executiveFinance); this file only draws.

import { useEffect, useRef } from "react";
import { X } from "lucide-react";
import { Badge, MetricList } from "./ui";
import { fmtKpi, shortDay } from "../lib/executive.js";
import { kpiDefinition } from "../lib/finance.js";
import { displayMoney } from "../lib/format";

export const STATUS_BADGE = {
  success: { tone: "success", text: "On target" },
  warning: { tone: "warning", text: "Near target" },
  failure: { tone: "danger", text: "Below target" },
  no_target: { tone: "neutral", text: "No target set" },
  unavailable: { tone: "neutral", text: "Not available" },
};
const AVAIL = { complete: "Complete", partial: "Partial: some organizations do not send every input", unavailable: "Not available" };

export function changeText(k) {
  if (k.change == null) return null;
  if (k.changeIsPoints) return `${k.change >= 0 ? "+" : ""}${(k.change * 100).toFixed(1)} pts`;
  return `${k.change >= 0 ? "+" : ""}${(k.change * 100).toFixed(1)}%`;
}

function thresholdText(k) {
  const t = k.threshold || {};
  if (t.kind === "range") {
    return t.low == null || t.high == null
      ? "No approved range yet: a Super Admin sets one per organization."
      : `On target between ${t.low} and ${t.high}; near target within ${Math.round((1 - (t.warning ?? 0.8)) * 100)}% outside that range; below target otherwise.`;
  }
  if (t.kind === "points") {
    return `On target at or above the target; near target down to ${Math.abs(t.warning ?? 0)} points below it; below target under that.`;
  }
  return `On target at ${Math.round((t.success ?? 1) * 100)}% of target or more; near target from ${Math.round((t.warning ?? 0.9) * 100)}%; below target under that.`;
}

const BASIS = { approved: "approved by a Super Admin", organization: "the organization's own monthly target" };

export default function KpiDetailDialog({ kpiCode, finance, names = {}, periodLabel, prevLabel, lastDataDay = {}, onClose }) {
  const ref = useRef(null);
  useEffect(() => {
    const d = ref.current;
    if (d && !d.open) d.showModal();
  }, []);
  const k = finance?.kpis.find((x) => x.code === kpiCode);
  const def = kpiDefinition(kpiCode);
  if (!k || !def) return null;
  const close = () => {
    ref.current?.close();
    onClose?.();
  };
  const st = STATUS_BADGE[k.status] || STATUS_BADGE.unavailable;
  const cur = finance.current;
  const missing = (key) => cur.availability?.[key]?.missing?.map((c) => names[c] || c) || [];
  const showRecon = kpiCode === "total_revenue" || kpiCode === "net_sales";

  return (
    <dialog ref={ref} className="modal modal-wide" aria-labelledby="kpi-detail-title" onCancel={(e) => (e.preventDefault(), close())}>
      <div className="modal-head">
        <div>
          <h2 id="kpi-detail-title">{def.label}</h2>
          <p className="small muted">{periodLabel} · all organizations</p>
        </div>
        <button type="button" className="icon-btn" aria-label="Close" onClick={close}>
          <X size={18} aria-hidden="true" />
        </button>
      </div>

      <MetricList
        rows={[
          ["This period", fmtKpi(def, k.value)],
          [`Previous (${prevLabel || "previous period"})`, k.previous == null ? "Not compared" : fmtKpi(def, k.previous)],
          ["Change", changeText(k) || "–"],
          ["Target", k.target == null ? "No target set" : `${fmtKpi(def, k.target)} (${BASIS[k.targetBasis] || "approved"})`],
          ["Status", <Badge key="s" tone={st.tone}>{st.text}</Badge>],
          ["Data", AVAIL[k.availability] || "–"],
        ]}
      />

      <p className="mt-3">{def.meaning}</p>
      <p className="fine-print">Formula: {def.formula}. {thresholdText(k)}</p>

      <div className="dashboard-grid mt-3">
        <section className="card trend-panel">
          <h3>If it falls short: possible causes to check</h3>
          <ul>
            {def.causes.map((c) => (
              <li key={c}>{c}</li>
            ))}
          </ul>
        </section>
        <div className="dashboard-side">
          <section className="card">
            <h3>Recommended actions</h3>
            <ul>
              {def.actions.map((a) => (
                <li key={a}>{a}</li>
              ))}
            </ul>
            <p className="small muted">Owner: {def.department} · Follow-up: {kpiDefinition(def.followUp)?.label || def.followUp}</p>
          </section>
        </div>
      </div>

      <h3 className="mt-3">By organization</h3>
      <div className="table-wrap" role="region" aria-label={`${def.label} by organization`} tabIndex={0}>
        <table>
          <thead>
            <tr>
              <th scope="col">Organization</th>
              <th scope="col" className="r">This period</th>
              <th scope="col" className="r">Previous</th>
              <th scope="col" className="r">Change</th>
              <th scope="col" className="r">Target</th>
              <th scope="col">Status</th>
              <th scope="col">Data through</th>
            </tr>
          </thead>
          <tbody>
            {finance.codes.map((code) => {
              const o = finance.orgs[code]?.find((x) => x.code === kpiCode);
              if (!o) return null;
              const s = STATUS_BADGE[o.status] || STATUS_BADGE.unavailable;
              return (
                <tr key={code}>
                  <th scope="row">{names[code] || code}</th>
                  <td className="r">{fmtKpi(def, o.value)}</td>
                  <td className="r">{o.previous == null ? <span className="muted">Not compared</span> : fmtKpi(def, o.previous)}</td>
                  <td className="r">{changeText(o) || "–"}</td>
                  <td className="r">{o.target == null ? <span className="muted">None</span> : fmtKpi(def, o.target)}</td>
                  <td>
                    <Badge tone={s.tone}>{s.text}</Badge>
                    {o.availability === "partial" ? <small className="health-warn">Partial data</small> : null}
                  </td>
                  <td>{lastDataDay[code] ? shortDay(lastDataDay[code]) : "–"}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      {showRecon ? (
        <>
          <h3 className="mt-3">From gross sales to total revenue</h3>
          <div className="table-wrap" role="region" aria-label="Gross sales to total revenue" tabIndex={0}>
            <table>
              <tbody>
                <tr><th scope="row">Gross sales</th><td className="r">{displayMoney(cur.gross_sales_php)}</td></tr>
                <tr><th scope="row">− Discounts</th><td className="r">{displayMoney(cur.discounts_php)}</td></tr>
                {cur.adjustments_php ? <tr><th scope="row">± Corrections by a Super Admin</th><td className="r">{displayMoney(cur.adjustments_php)}</td></tr> : null}
                <tr>
                  <th scope="row">− Returns and refunds{missing("returns").length ? <small className="health-warn"> Not sent by {missing("returns").join(", ")}</small> : null}</th>
                  <td className="r">{cur.returns_php == null ? "N/A" : displayMoney(cur.returns_php)}</td>
                </tr>
                <tr><th scope="row">− Sales allowances <small className="muted">No organization records them</small></th><td className="r">N/A</td></tr>
                <tr><th scope="row"><strong>= Net sales</strong></th><td className="r"><strong>{displayMoney(cur.net_sales_php)}</strong></td></tr>
                <tr><th scope="row">+ Other operating revenue <small className="muted">shipping fees charged</small></th><td className="r">{displayMoney(cur.other_operating_revenue_php)}</td></tr>
                <tr><th scope="row"><strong>= Total revenue</strong></th><td className="r"><strong>{displayMoney(cur.total_revenue_php)}</strong></td></tr>
                <tr><th scope="row"><span className="muted">VAT collected for the government (not revenue)</span></th><td className="r muted">{displayMoney(cur.vat_collected_php)}</td></tr>
              </tbody>
            </table>
          </div>
        </>
      ) : null}

      {kpiCode === "gross_margin_pct" ? (
        <p className="fine-print mt-3">
          Gross profit {cur.gross_profit_php == null ? "is not available" : displayMoney(cur.gross_profit_php)} on {displayMoney(cur.costed_revenue_php)} of revenue
          with a recorded cost ({cur.cost_coverage_pct == null ? "–" : `${cur.cost_coverage_pct.toFixed(0)}%`} of net sales).
          {missing("cost").length ? ` ${missing("cost").join(", ")} send${missing("cost").length === 1 ? "s" : ""} no product costs, so ${missing("cost").length === 1 ? "its" : "their"} revenue is left out.` : ""}
          {" "}Shipping fees have no recorded delivery cost, so they are left out too. Nothing is assumed to cost zero.
        </p>
      ) : null}
      {kpiCode === "inventory_turnover" ? (
        <p className="fine-print mt-3">
          {finance.turnover.reason === "needs_update"
            ? "Inventory turnover needs database update 57, which reads stock value per day."
            : "Average inventory is taken over the days with a stock snapshot in the period. Partial means snapshots cover under half of the days, or under 95% of products carry a cost."}
        </p>
      ) : null}
      {kpiCode === "avg_order_value" ? (
        <p className="fine-print mt-3">Both sides count the same completed orders on their order day: later refunds do not lower the value of orders they did not touch.</p>
      ) : null}
    </dialog>
  );
}
