"use client";

// Super Admin: the financial data each organization sends, how its figures are treated, and the KPI targets and
// thresholds the Executive Dashboard measures against (database update 57). Every change goes through an audited
// function; executives only read. Targets are never invented: a KPI without an approved target shows "No target set".

import { useEffect, useState } from "react";
import { apiRpc, apiSelect, explainApiError } from "../lib/platform";
import { dateTimeLabel } from "../lib/format";
import { PRIMARY_KPIS } from "../lib/finance.js";

const yes = (v) => (v == null ? "Unknown" : v ? "Yes" : "No");
const KIND = { attainment: "Share of target", points: "Points from target", range: "Approved range" };

function thresholdLine(t) {
  if (t.kind === "range") return t.range_low == null || t.range_high == null ? "No range set" : `${t.range_low} to ${t.range_high}`;
  if (t.kind === "points") return `on target ≥ target ${Number(t.success_value) >= 0 ? "+" : ""}${t.success_value} pts · near ≥ target ${t.warning_value} pts`;
  return `on target ≥ ${Math.round(Number(t.success_value) * 100)}% · near ≥ ${Math.round(Number(t.warning_value) * 100)}%`;
}

export default function FinancialGovernancePanel({ organizations = [] }) {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  const [done, setDone] = useState(null);
  const [busy, setBusy] = useState(false);
  const [target, setTarget] = useState({ scope: "ALL", kpi: "total_revenue", month: "", value: "" });
  const [range, setRange] = useState({ scope: "", low: "", high: "" });

  const load = () =>
    Promise.all([
      apiSelect("v_financial_policy", { order: "org_code", ascending: true }),
      apiSelect("v_kpi_targets", { order: "target_month", ascending: false, limit: 500 }),
      apiSelect("v_kpi_thresholds", { order: "scope", ascending: true }),
    ])
      .then(([policy, targets, thresholds]) => {
        setData({ policy, targets, thresholds });
        setError(null);
      })
      .catch((e) => setError(explainApiError(e, "Financial data and KPI settings")));
  useEffect(() => {
    load();
  }, []);

  async function run(fn, args, message) {
    setBusy(true);
    setDone(null);
    try {
      await apiRpc(fn, args);
      setDone(message);
      await load();
    } catch (err) {
      setError(explainApiError(err, "Financial data and KPI settings"));
    } finally {
      setBusy(false);
    }
  }

  const label = (code) => PRIMARY_KPIS.find((k) => k.code === code)?.label || code;
  const scopes = ["ALL", ...organizations.map((o) => o.org_code)];

  return (
    <section className="card">
      <div className="section-head">
        <h2>Financial Data &amp; KPIs</h2>
        <p className="muted small">
          What each organization sends, how its revenue is counted, and the targets and thresholds the Executive Dashboard uses. Changes are audited.
        </p>
      </div>
      {error ? <p className={error.kind === "missing" ? "info-banner" : "form-error"}>{error.kind === "missing" ? "These settings need database update 57, which is not applied yet." : error.text}</p> : null}
      {done ? (
        <p className="info-banner" role="status">
          {done}
        </p>
      ) : null}
      {data ? (
        <>
          <h3>Data each organization sends</h3>
          <div className="table-wrap" tabIndex={0} role="region" aria-label="Financial data each organization sends">
            <table>
              <thead>
                <tr>
                  <th scope="col">Organization</th>
                  <th scope="col">Product costs</th>
                  <th scope="col">Returns</th>
                  <th scope="col">Expenses</th>
                  <th scope="col">Stock costs</th>
                  <th scope="col">Allowances</th>
                  <th scope="col">Prices include VAT</th>
                  <th scope="col">Shipping fees charged</th>
                  <th scope="col">Note</th>
                </tr>
              </thead>
              <tbody>
                {data.policy.map((p) => (
                  <tr key={p.org_code}>
                    <th scope="row">{p.org_code}</th>
                    <td>{yes(p.sends_cost)}</td>
                    <td>{yes(p.sends_returns)}</td>
                    <td>{yes(p.sends_expenses)}</td>
                    <td>{yes(p.sends_inventory_cost)}</td>
                    <td>{yes(p.sends_allowances)}</td>
                    <td>{yes(p.prices_include_vat)}</td>
                    <td>
                      <label className="sr-only" htmlFor={`ship-${p.org_code}`}>
                        Shipping fees for {p.org_code}
                      </label>
                      <select
                        id={`ship-${p.org_code}`}
                        value={p.shipping_fee_treatment}
                        disabled={busy}
                        onChange={(e) =>
                          run("admin_set_financial_policy", { p_org_code: p.org_code, p_policy: { shipping_fee_treatment: e.target.value } },
                            `${p.org_code}: shipping fees are now ${e.target.value === "excluded" ? "left out of revenue" : "counted as other operating revenue"}.`)
                        }
                      >
                        <option value="other_operating_revenue">Other operating revenue</option>
                        <option value="excluded">Left out of revenue</option>
                      </select>
                    </td>
                    <td className="small">{p.note || "–"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <h3 className="mt-3">Targets</h3>
          <form
            className="inline-form"
            onSubmit={(e) => {
              e.preventDefault();
              run(
                "admin_set_kpi_target",
                { p_scope: target.scope, p_kpi_code: target.kpi, p_month: `${target.month}-01`, p_value: Number(target.value) },
                `${target.scope === "ALL" ? "Group" : target.scope} ${label(target.kpi).toLowerCase()} target for ${target.month} saved.`,
              );
            }}
          >
            <label className="field">
              <span>For</span>
              <select value={target.scope} onChange={(e) => setTarget({ ...target, scope: e.target.value })}>
                {scopes.map((s) => (
                  <option key={s} value={s}>
                    {s === "ALL" ? "The group" : s}
                  </option>
                ))}
              </select>
            </label>
            <label className="field">
              <span>KPI</span>
              <select value={target.kpi} onChange={(e) => setTarget({ ...target, kpi: e.target.value })}>
                {PRIMARY_KPIS.filter((k) => k.code !== "inventory_turnover").map((k) => (
                  <option key={k.code} value={k.code}>
                    {k.label}
                    {k.unit === "pct" ? " (%)" : k.unit === "money" ? " (PHP)" : ""}
                  </option>
                ))}
              </select>
            </label>
            <label className="field">
              <span>Month</span>
              <input type="month" required value={target.month} onChange={(e) => setTarget({ ...target, month: e.target.value })} />
            </label>
            <label className="field">
              <span>Target</span>
              <input type="number" step="any" required value={target.value} onChange={(e) => setTarget({ ...target, value: e.target.value })} />
            </label>
            <button type="submit" className="btn btn-primary" disabled={busy}>
              Save target
            </button>
          </form>
          {data.targets.length ? (
            <div className="table-wrap mt-2" tabIndex={0} role="region" aria-label="KPI targets">
              <table>
                <thead>
                  <tr>
                    <th scope="col">For</th>
                    <th scope="col">KPI</th>
                    <th scope="col">Month</th>
                    <th scope="col" className="r">Target</th>
                    <th scope="col">Set</th>
                    <th scope="col" />
                  </tr>
                </thead>
                <tbody>
                  {data.targets.map((t) => (
                    <tr key={`${t.scope}-${t.kpi_code}-${t.target_month}`}>
                      <td>{t.scope === "ALL" ? "The group" : t.scope}</td>
                      <td>{label(t.kpi_code)}</td>
                      <td>{String(t.target_month).slice(0, 7)}</td>
                      <td className="r">{Number(t.target_value).toLocaleString("en-PH")}</td>
                      <td>{dateTimeLabel(t.set_at)}</td>
                      <td>
                        <button
                          type="button"
                          className="btn btn-ghost"
                          disabled={busy}
                          onClick={() =>
                            run("admin_set_kpi_target", { p_scope: t.scope, p_kpi_code: t.kpi_code, p_month: String(t.target_month).slice(0, 10), p_value: null },
                              "Target removed.")
                          }
                        >
                          Remove
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : (
            <p className="muted small mt-2">No approved targets yet, so the KPI cards show “No target set”.</p>
          )}

          <h3 className="mt-3">Thresholds</h3>
          <div className="table-wrap" tabIndex={0} role="region" aria-label="KPI thresholds">
            <table>
              <thead>
                <tr>
                  <th scope="col">For</th>
                  <th scope="col">KPI</th>
                  <th scope="col">Kind</th>
                  <th scope="col">Rule</th>
                </tr>
              </thead>
              <tbody>
                {data.thresholds.map((t) => (
                  <tr key={`${t.scope}-${t.kpi_code}`}>
                    <td>{t.scope === "*" ? "Default" : t.scope}</td>
                    <td>{label(t.kpi_code)}</td>
                    <td>{KIND[t.kind] || t.kind}</td>
                    <td>{thresholdLine(t)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <form
            className="inline-form mt-2"
            onSubmit={(e) => {
              e.preventDefault();
              run(
                "admin_set_kpi_threshold",
                { p_scope: range.scope, p_kpi_code: "inventory_turnover", p_kind: "range", p_success: null, p_warning: 0.8, p_low: Number(range.low), p_high: Number(range.high) },
                `${range.scope}: inventory turnover range set to ${range.low} to ${range.high}.`,
              );
            }}
          >
            <label className="field">
              <span>Inventory turnover range for</span>
              <select required value={range.scope} onChange={(e) => setRange({ ...range, scope: e.target.value })}>
                <option value="">Choose…</option>
                {organizations.map((o) => (
                  <option key={o.org_code} value={o.org_code}>
                    {o.org_code}
                  </option>
                ))}
              </select>
            </label>
            <label className="field">
              <span>From</span>
              <input type="number" step="any" min="0" required value={range.low} onChange={(e) => setRange({ ...range, low: e.target.value })} />
            </label>
            <label className="field">
              <span>To</span>
              <input type="number" step="any" min="0" required value={range.high} onChange={(e) => setRange({ ...range, high: e.target.value })} />
            </label>
            <button type="submit" className="btn btn-secondary" disabled={busy}>
              Save range
            </button>
          </form>
        </>
      ) : null}
    </section>
  );
}
