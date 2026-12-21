"use client";

// Drill-through (Enterprise BI specification 09): the order lines or returns behind a number, paginated, with totals
// over the whole selection so they can be checked against the bar or cell they came from. Reads api.drill_lines_v1,
// which re-checks organization scope and masks customer identifiers. Export carries the filters in the file name and
// its first rows, and is recorded in the audit log where the export log is available.

import { useEffect, useRef, useState } from "react";
import { Download, X } from "lucide-react";
import { EXPORT_NOT_AUDITED, apiRpc, downloadCsv, explainApiError, logExportEvent, toCsv } from "../lib/platform";
import { countFmt, dayLabel, displayMoney, pctValue } from "../lib/format";

const SORTS = {
  sales: [
    ["date_desc", "Newest first"],
    ["date_asc", "Oldest first"],
    ["amount_desc", "Largest sale first"],
    ["profit_asc", "Lowest profit first"],
  ],
  returns: [
    ["date_desc", "Newest first"],
    ["date_asc", "Oldest first"],
    ["amount_desc", "Largest refund first"],
  ],
};
const PAGE_SIZE = 50;
const EXPORT_LIMIT = 5000;

export function describeFilters(filters = {}) {
  const parts = Object.entries(filters || {}).map(([k, v]) => `${k.replace(/_/g, " ")}: ${[].concat(v).join(", ")}`);
  return parts.length ? parts.join(" · ") : "No other filters";
}

export default function DrillThroughDrawer({ query, onClose }) {
  const ref = useRef(null);
  const [kind, setKind] = useState(query?.kind || "sales");
  const [sort, setSort] = useState("date_desc");
  const [page, setPage] = useState(1);
  const [state, setState] = useState({ status: "loading" });
  const [exporting, setExporting] = useState(false);
  const [auditWarn, setAuditWarn] = useState(false);

  useEffect(() => {
    const d = ref.current;
    if (d && !d.open) d.showModal();
  }, []);

  useEffect(() => {
    setPage(1);
  }, [kind, sort]);

  useEffect(() => {
    let cancelled = false;
    setState((s) => ({ ...s, status: "loading" }));
    apiRpc("drill_lines_v1", {
      p_from: query.from,
      p_to: query.to,
      p_org_codes: query.orgCodes?.length ? query.orgCodes : null,
      p_filters: query.filters || {},
      p_kind: kind,
      p_sort: sort,
      p_page: page,
      p_page_size: PAGE_SIZE,
    })
      .then((data) => !cancelled && setState({ status: "ready", data }))
      .catch((error) => !cancelled && setState({ status: "error", error: explainApiError(error, "Drill-through") }));
    return () => {
      cancelled = true;
    };
  }, [query, kind, sort, page]);

  async function exportAll() {
    setExporting(true);
    try {
      const rows = [];
      for (let p = 1; rows.length < EXPORT_LIMIT; p += 1) {
        const data = await apiRpc("drill_lines_v1", {
          p_from: query.from,
          p_to: query.to,
          p_org_codes: query.orgCodes?.length ? query.orgCodes : null,
          p_filters: query.filters || {},
          p_kind: kind,
          p_sort: sort,
          p_page: p,
          p_page_size: 200,
        });
        rows.push(...(data.rows || []));
        if (p >= data.pages) break;
      }
      const header = [
        [`# OmniSpace drill-through (${kind})`],
        [`# Period ${query.from} to ${query.to}; organizations ${query.orgCodes?.join(" ") || "all you can see"}; ${describeFilters(query.filters)}`],
        ["# Amounts in PHP. Customer identifiers are masked."],
      ];
      const cols = rows.length ? Object.keys(rows[0]).filter((c) => c !== "batch_id") : [];
      const text = header.map((h) => h.join(",")).join("\r\n") + "\r\n" + toCsv(cols, rows.map((r) => cols.map((c) => r[c])));
      downloadCsv(`omnispace-${kind}-lines-${query.from}-to-${query.to}.csv`, text);
      const logged = await logExportEvent({ screen: "drill_through", rowCount: rows.length, details: { kind, from: query.from, to: query.to, filters: query.filters || {}, orgs: query.orgCodes || null } });
      setAuditWarn(!logged);
    } catch (error) {
      setState({ status: "error", error: explainApiError(error, "Export") });
    } finally {
      setExporting(false);
    }
  }

  const close = () => {
    ref.current?.close();
    onClose();
  };
  const data = state.data;
  const t = data?.totals || {};

  return (
    <dialog ref={ref} className="modal modal-wide" aria-labelledby="drill-title" onCancel={(e) => (e.preventDefault(), close())}>
      <div className="modal-head">
        <div>
          <h2 id="drill-title">{query.title || "Transactions behind this number"}</h2>
          <p className="small muted">
            {dayLabel(query.from)} – {dayLabel(query.to)} · {query.orgCodes?.length ? query.orgCodes.join(", ") : "all organizations you can see"} ·{" "}
            {describeFilters(query.filters)}
          </p>
        </div>
        <button type="button" className="icon-btn" aria-label="Close" onClick={close}>
          <X size={18} aria-hidden="true" />
        </button>
      </div>

      <div className="toolbar drill-toolbar">
        <div className="olap-seg" role="radiogroup" aria-label="Show">
          {[
            ["sales", "Sales lines"],
            ["returns", "Returns"],
          ].map(([k, label]) => (
            <button key={k} type="button" role="radio" aria-checked={kind === k} className={kind === k ? "on" : ""} onClick={() => setKind(k)}>
              {label}
            </button>
          ))}
        </div>
        <label className="field inline-field">
          <span>Sort</span>
          <select value={sort} onChange={(e) => setSort(e.target.value)}>
            {SORTS[kind].map(([v, l]) => (
              <option key={v} value={v}>
                {l}
              </option>
            ))}
          </select>
        </label>
        <button type="button" className="btn btn-outline" onClick={exportAll} disabled={exporting || state.status !== "ready" || !t.lines}>
          <Download size={16} aria-hidden="true" /> {exporting ? "Exporting…" : "Export CSV"}
        </button>
      </div>

      {state.status === "error" ? (
        <p className="form-error" role="alert">
          {state.error?.text}
        </p>
      ) : null}
      {auditWarn ? (
        <p className="form-error" role="status">
          {EXPORT_NOT_AUDITED}
        </p>
      ) : null}

      {data ? (
        <>
          <div className="summary-strip drill-totals" aria-live="polite">
            {kind === "sales" ? (
              <>
                <span>
                  <strong>{countFmt(t.lines)}</strong> lines in {countFmt(t.orders)} orders
                </span>
                <span>
                  <strong>{countFmt(t.units)}</strong> units
                </span>
                <span>
                  Net sales <strong>{displayMoney(t.net_sales)}</strong>
                </span>
                <span>
                  Gross profit <strong>{t.gross_profit == null ? "N/A" : displayMoney(t.gross_profit)}</strong>
                </span>
              </>
            ) : (
              <>
                <span>
                  <strong>{countFmt(t.lines)}</strong> return lines
                </span>
                <span>
                  <strong>{countFmt(t.units)}</strong> units
                </span>
                <span>
                  Refunds <strong>{displayMoney(t.refunds)}</strong>
                </span>
                <span>
                  Cost back to stock <strong>{t.cost_reversal == null ? "N/A" : displayMoney(t.cost_reversal)}</strong>
                </span>
              </>
            )}
          </div>
          {kind === "sales" ? (
            <p className="fine-print">Net sales here are before returns; refunds for these sales are under Returns, on the day of the return.</p>
          ) : null}
          <div className="table-wrap" role="region" aria-label="Transactions" tabIndex={0}>
            {data.rows?.length ? (
              <table className="drill-table">
                <thead>
                  {kind === "sales" ? (
                    <tr>
                      <th scope="col">Date</th>
                      <th scope="col">Organization</th>
                      <th scope="col">Order</th>
                      <th scope="col">Product</th>
                      <th scope="col">Channel</th>
                      <th scope="col">Customer</th>
                      <th scope="col" className="r">Qty</th>
                      <th scope="col" className="r">Discount</th>
                      <th scope="col" className="r">Net sales</th>
                      <th scope="col" className="r">Gross profit</th>
                      <th scope="col" className="r">Margin</th>
                    </tr>
                  ) : (
                    <tr>
                      <th scope="col">Date</th>
                      <th scope="col">Organization</th>
                      <th scope="col">Return</th>
                      <th scope="col">Product</th>
                      <th scope="col">Reason</th>
                      <th scope="col" className="r">Qty</th>
                      <th scope="col" className="r">Refund</th>
                      <th scope="col" className="r">Cost back</th>
                    </tr>
                  )}
                </thead>
                <tbody>
                  {data.rows.map((r, i) =>
                    kind === "sales" ? (
                      <tr key={`${r.organization}-${r.order_id}-${r.line_no}-${i}`}>
                        <td>{dayLabel(r.date)}</td>
                        <td>{r.organization}</td>
                        <td>
                          {r.order_id}
                          <small>line {r.line_no}</small>
                        </td>
                        <td className="wrap-cell">
                          {r.product}
                          <small>
                            {r.category} · {r.subcategory}
                          </small>
                        </td>
                        <td>{r.channel}</td>
                        <td>{r.customer}</td>
                        <td className="r">{countFmt(r.quantity)}</td>
                        <td className="r">{displayMoney(r.discount)}</td>
                        <td className="r">{displayMoney(r.net_sales)}</td>
                        <td className={`r ${Number(r.gross_profit) < 0 ? "error" : ""}`}>{r.gross_profit == null ? "N/A" : displayMoney(r.gross_profit)}</td>
                        <td className="r">{r.margin_pct == null ? "N/A" : pctValue(r.margin_pct)}</td>
                      </tr>
                    ) : (
                      <tr key={`${r.organization}-${r.return_id}-${i}`}>
                        <td>{dayLabel(r.date)}</td>
                        <td>{r.organization}</td>
                        <td>
                          {r.return_id}
                          <small>order {r.order_id}</small>
                        </td>
                        <td className="wrap-cell">
                          {r.product}
                          <small>{r.category}</small>
                        </td>
                        <td>{r.reason || <span className="muted">Not given</span>}</td>
                        <td className="r">{countFmt(r.quantity)}</td>
                        <td className="r">{displayMoney(r.refund)}</td>
                        <td className="r">{r.cost_reversal == null ? "N/A" : displayMoney(r.cost_reversal)}</td>
                      </tr>
                    ),
                  )}
                </tbody>
              </table>
            ) : (
              <div className="empty">
                <p>No {kind === "sales" ? "sales lines" : "returns"} match this selection.</p>
              </div>
            )}
          </div>
          <div className="modal-actions drill-pager">
            <span className="small muted">
              Page {data.page} of {data.pages}
              {state.status === "loading" ? " · loading…" : ""}
            </span>
            <button type="button" className="btn btn-outline" disabled={page <= 1 || state.status === "loading"} onClick={() => setPage(page - 1)}>
              Previous
            </button>
            <button type="button" className="btn btn-outline" disabled={page >= data.pages || state.status === "loading"} onClick={() => setPage(page + 1)}>
              Next
            </button>
          </div>
        </>
      ) : state.status === "loading" ? (
        <p className="muted">Loading the transactions…</p>
      ) : null}
    </dialog>
  );
}
