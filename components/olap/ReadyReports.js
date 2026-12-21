"use client";

import { useState } from "react";
import { Download, Play, SquareArrowOutUpRight } from "lucide-react";
import {
  addDays,
  buildPivot,
  buildPivotRequest,
  buildRequest,
  cellText,
  dimLabel,
  explainError,
  measureLabel,
  pivotCsv,
  tableCsv,
  toCsv,
} from "../../lib/olap";
import { REPORTS, addChannelShare, lastFullQuarter } from "../../lib/olapReports";
import { EXPORT_NOT_AUDITED, logExportEvent, logReportRun } from "../../lib/platform";
import { DEMO_ENABLED } from "../../lib/config";
import PivotTable from "./PivotTable";
import ResultTable from "./ResultTable";

const SHARE_COLUMNS = [
  { key: "share_orders", label: "Share of orders" },
  { key: "share_net_sales", label: "Share of net sales" },
];

// The full Explorer state for a report, with the dates chosen on this tab.
export function reportState(report, dates, today) {
  const q = report.lastQuarter ? lastFullQuarter(today) : null;
  return {
    filters: {},
    limit: 1000,
    ...report.state,
    dateFrom: q ? q.from : dates.from,
    dateTo: q ? q.to : dates.to,
  };
}

function rowsToCsv(report, state, data, pivot) {
  if (pivot) return pivotCsv(pivot);
  const measures = buildRequest(state).p_measures;
  if (!report.share) return tableCsv(data, state.dimensions, state.mode, measures);
  // the two share columns are on screen too, so they go in the file
  const header = [...state.dimensions.map(dimLabel), ...measures.map(measureLabel), ...SHARE_COLUMNS.map((c) => `${c.label} (%)`)];
  const rows = (data.rows || []).map((r) => [
    ...state.dimensions.map((d) => cellText(r, d, state.mode)),
    ...measures.map((m) => (r[m] == null ? null : Number(r[m]))),
    ...SHARE_COLUMNS.map((c) => r[c.key]),
  ]);
  return toCsv(header, rows);
}

function ReportResult({ report, state, out, source, today, onDownload }) {
  if (out.status === "loading") return <p className="muted">Running…</p>;
  if (out.status === "error") return <p className={out.error.kind === "missing" ? undefined : "error"}>{out.error.text}</p>;
  const { data, pivot } = out;
  if (!data) return null;
  if ((data.rows || []).length === 0) return <p className="muted">No sales match this report for these dates.</p>;
  return (
    <>
      <div className="olap-toolbar">
        <span className="muted small">
          {state.dateFrom} to {state.dateTo} · {pivot ? `${pivot.rows.length} rows` : `${data.row_count} rows`}
          {data.truncated ? " · cut at the row limit" : ""}
        </span>
        <span className="olap-spacer" />
        <button type="button" className="ghost olap-small-btn" onClick={() => onDownload(rowsToCsv(report, state, data, pivot), `${source === "demo" ? "DEMO-" : ""}${report.id}-${today}.csv`, report)}>
          <Download size={14} aria-hidden="true" /> Export CSV
        </button>
      </div>
      {pivot ? (
        <PivotTable pivot={pivot} />
      ) : (
        <ResultTable
          result={data}
          dims={state.dimensions}
          mode={state.mode}
          measures={buildRequest(state).p_measures}
          extraColumns={report.share ? SHARE_COLUMNS : []}
        />
      )}
    </>
  );
}

export default function ReadyReports({ run, today, source, onOpen, onUseDemo }) {
  const [dates, setDates] = useState({ from: addDays(today, -365), to: addDays(today, -1) });
  const [outs, setOuts] = useState({}); // report id -> { status, data, pivot, error, state }
  const [missing, setMissing] = useState(false);
  const [auditWarn, setAuditWarn] = useState(false);

  // Report runs on warehouse data are recorded in Activity Logs (database update 58). A failed record never stops
  // the report; it only shows a warning.
  const audit = (report, payload) => {
    if (source === "demo") return;
    logReportRun({ reportKey: report.id, reportTitle: report.name, ...payload }).then((logged) => {
      if (!logged) setAuditWarn(true);
    });
  };

  const runReport = async (report) => {
    const state = reportState(report, dates, today);
    setOuts((o) => ({ ...o, [report.id]: { status: "loading", state } }));
    const started = Date.now();
    try {
      if (report.pivot) {
        const rowDims = state.dimensions.filter((d) => d !== report.pivot.colDim);
        const data = await run(buildPivotRequest(state, rowDims, report.pivot.colDim));
        const pivot = buildPivot(data, rowDims, report.pivot.colDim, report.pivot.measure);
        setOuts((o) => ({ ...o, [report.id]: { status: "ready", data, pivot, state } }));
        audit(report, { requestPayload: { from: dates.from, to: dates.to }, rowCount: (data?.rows || []).length, durationMs: Date.now() - started });
      } else {
        let data = await run(buildRequest(state));
        if (report.share) data = addChannelShare(data);
        setOuts((o) => ({ ...o, [report.id]: { status: "ready", data, state } }));
        audit(report, { requestPayload: { from: dates.from, to: dates.to }, rowCount: (data?.rows || []).length, durationMs: Date.now() - started });
      }
    } catch (e) {
      const error = explainError(e);
      audit(report, { requestPayload: { from: dates.from, to: dates.to }, durationMs: Date.now() - started, status: "error", errorCode: error.kind || "error" });
      if (error.kind === "missing") setMissing(true);
      setOuts((o) => ({ ...o, [report.id]: { status: "error", error, state } }));
    }
  };

  const download = (text, name, report) => {
    if (source !== "demo" && report) {
      logExportEvent({ screen: `report_center:${report.id}`, rowCount: Math.max(0, text.split("\n").length - 2), details: { from: dates.from, to: dates.to } })
        .then((logged) => { if (!logged) setAuditWarn(true); });
    }
    const blob = new Blob([text], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = name;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };

  return (
    <>
      <section className="card olap-builder" aria-label="Report dates">
        <div className="olap-row">
          <label className="olap-inline">From
            <input type="date" value={dates.from} max={dates.to} onChange={(e) => setDates((d) => ({ ...d, from: e.target.value }))} />
          </label>
          <label className="olap-inline">To
            <input type="date" value={dates.to} min={dates.from} onChange={(e) => setDates((d) => ({ ...d, to: e.target.value }))} />
          </label>
          <span className="muted small">Each report runs through the same query as the Explorer. Open one in the Explorer to keep drilling.</span>
        </div>
        {auditWarn ? <p className="form-error small" role="status">{EXPORT_NOT_AUDITED}</p> : null}
        {missing && source !== "demo" && onUseDemo ? (
          <p>
            The warehouse cannot run reports yet.{" "}
            <button type="button" className="olap-small-btn" onClick={onUseDemo}>Use demo data</button>
          </p>
        ) : null}
      </section>

      <div className="olap-reports">
        {REPORTS.filter((r) => DEMO_ENABLED || !r.unavailable).map((r) => {
          const out = outs[r.id];
          const state = r.unavailable ? null : reportState(r, dates, today);
          return (
            <section key={r.id} className="card olap-report" aria-label={r.name}>
              <div className="olap-report-head">
                <div>
                  <h2>{r.name}</h2>
                  <span className="olap-tag">{r.operation}</span>
                  {r.lastQuarter ? <span className="muted small"> · last full quarter</span> : null}
                </div>
                {r.unavailable ? null : (
                  <div className="olap-row">
                    {!r.needs ? (
                      <button type="button" className="olap-small-btn" onClick={() => runReport(r)}>
                        <Play size={14} aria-hidden="true" /> Run
                      </button>
                    ) : null}
                    <button type="button" className="ghost olap-small-btn" onClick={() => onOpen(state, r.pivot)}>
                      <SquareArrowOutUpRight size={14} aria-hidden="true" /> Open in Explorer
                    </button>
                  </div>
                )}
              </div>
              {r.unavailable ? <p className="muted small">Not available yet. {r.unavailable}</p> : null}
              {r.needs ? <p className="muted small">{r.needs}</p> : null}
              {out ? <ReportResult report={r} state={out.state} out={out} source={source} today={today} onDownload={download} /> : null}
            </section>
          );
        })}
      </div>
    </>
  );
}
