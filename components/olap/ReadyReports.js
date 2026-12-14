"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { ChevronRight, Download, Play, RefreshCw, SquareArrowOutUpRight } from "lucide-react";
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
import { REPORTS, STOCK_LEVELS, addChannelShare, lastFullQuarter, stockCsvRows, stockDrill, stockRequest } from "../../lib/olapReports";
import {
  STATUS_LABEL,
  csvDataRows,
  exportArgs,
  exportTooLarge,
  explainHistoryError,
  historyTime,
  recordExport,
  runFinishArgs,
  runStartArgs,
} from "../../lib/olapAudit";
import { DEMO_ENABLED } from "../../lib/config";
import PivotTable from "./PivotTable";
import ResultTable from "./ResultTable";

const SHARE_COLUMNS = [
  { key: "share_orders", label: "Share of orders" },
  { key: "share_net_sales", label: "Share of net sales" },
];

// The full Explorer state for a report, with the dates and the organization chosen on this tab.
export function reportState(report, dates, today, org = null) {
  const q = report.lastQuarter ? lastFullQuarter(today) : null;
  const own = report.state?.filters || {};
  return {
    limit: 1000,
    ...report.state,
    filters: org ? { ...own, organization: [org] } : { ...own },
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

const fileName = (source, report, today) => `${source === "demo" ? "DEMO-" : ""}${report.code}-${report.id}-${today}.csv`;

function download(text, name) {
  const blob = new Blob([text], { type: "text/csv;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function ExportButton({ onClick, busy }) {
  return (
    <button type="button" className="ghost olap-small-btn" onClick={onClick} disabled={busy} title="CSV of the table on screen. The export is recorded in the audit log first.">
      <Download size={14} aria-hidden="true" /> {busy ? "Recording…" : "Export CSV"}
    </button>
  );
}

function ExportNote({ note }) {
  if (!note) return null;
  return <p className={note.kind === "error" ? "olap-warn small" : "muted small"}>{note.text}</p>;
}

function ReportResult({ report, state, out, onExport, note, busy }) {
  if (out.status === "loading") return <p className="muted">Running…</p>;
  if (out.status === "error") return <p className={out.error.kind === "missing" ? undefined : "error"}>{out.error.text}</p>;
  const { data, pivot } = out;
  if (!data) return null;
  if ((data.rows || []).length === 0) return <p className="muted">No sales match this report for these dates.</p>;
  return (
    <>
      <div className="olap-toolbar">
        <span className="muted small">
          {state.dateFrom} to {state.dateTo}
          {state.filters?.organization?.length === 1 ? ` · ${state.filters.organization[0]} only` : ""} ·{" "}
          {pivot ? `${pivot.rows.length} rows` : `${data.row_count} rows`}
          {data.truncated ? " · cut at the row limit" : ""}
        </span>
        <span className="olap-spacer" />
        <ExportButton busy={busy} onClick={() => onExport({ data, pivot, state })} />
      </div>
      <ExportNote note={note} />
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

const fmtInt = (v) => (v == null ? "–" : Number(v).toLocaleString("en-US"));
const fmtDays = (v) => (v == null ? "–" : Number(v).toFixed(1));

// Stock coverage (4.5.1): organization -> category -> product, at each organization's latest snapshot.
function StockResult({ out, onDrill, onBack, onExport, note, busy }) {
  const { data, crumbs = [], label } = out;
  const path = crumbs.length ? (
    <nav className="olap-crumbs" aria-label="Drill-down path">
      {crumbs.map((c, i) => (
        <span key={i}>
          <button type="button" className="olap-link" onClick={() => onBack(i)} title="Roll back up to this level">
            {c.label}
          </button>
          <span className="muted" aria-hidden="true"> › </span>
        </span>
      ))}
      <span aria-current="page">{label}</span>
    </nav>
  ) : null;
  if (out.status === "loading") return <>{path}<p className="muted">Running…</p></>;
  if (out.status === "error") return <>{path}<p className={out.error.kind === "missing" ? undefined : "error"}>{out.error.text}</p></>;
  if (!data) return null;
  const level = data.level;
  const t = data.total || {};
  const next = STOCK_LEVELS[STOCK_LEVELS.indexOf(level) + 1];
  const drillKey = level === "organization" ? "organization" : level === "category" ? "category" : null;
  const cell = (r, key, text) =>
    drillKey === key ? (
      <button type="button" className="olap-drill" onClick={() => onDrill(r)} title={`Drill down: ${text} by ${next}`}>
        {text}
        <ChevronRight size={14} aria-hidden="true" />
      </button>
    ) : (
      text
    );
  return (
    <>
      {path}
      {(data.rows || []).length === 0 ? (
        <p className="muted">No stock snapshot has been received for this scope yet, so there is nothing to show.</p>
      ) : (
        <>
          <div className="olap-toolbar">
            <span className="muted small">
              {data.row_count} rows by {level}
              {data.truncated ? " · cut at the row limit" : ""}
            </span>
            <span className="olap-spacer" />
            <ExportButton busy={busy} onClick={() => onExport(data)} />
          </div>
          <ExportNote note={note} />
          <p className="muted small">
            Each organization is read at its latest stock snapshot. Days of inventory is stock on hand divided by the average
            units sold per day in the 30 days up to that snapshot; “–” means nothing sold in those 30 days.
            {t.first_snapshot_date && t.first_snapshot_date !== t.last_snapshot_date
              ? ` Snapshot dates differ by organization (${t.first_snapshot_date} to ${t.last_snapshot_date}).`
              : ""}
          </p>
          <div className="scroll">
            <table className="olap-table">
              <thead>
                <tr>
                  <th scope="col">Organization</th>
                  {level !== "organization" ? <th scope="col">Category</th> : null}
                  {level === "product" ? <th scope="col">Product</th> : null}
                  {level === "product" ? <th scope="col">SKU</th> : null}
                  {level !== "product" ? <th scope="col" className="r">Products</th> : null}
                  <th scope="col" className="r">On hand</th>
                  <th scope="col" className="r">Units sold, 30 days</th>
                  <th scope="col" className="r">Days of inventory</th>
                  <th scope="col" className="r">Out of stock</th>
                  <th scope="col" className="r">Low stock</th>
                  <th scope="col">Snapshot</th>
                </tr>
              </thead>
              <tbody>
                {data.rows.map((r, i) => (
                  <tr key={i}>
                    <td>{cell(r, "organization", r.organization)}</td>
                    {level !== "organization" ? <td className={r.category == null ? "olap-blank" : undefined}>{cell(r, "category", r.category ?? "(blank)")}</td> : null}
                    {level === "product" ? <td>{r.product}</td> : null}
                    {level === "product" ? <td className={r.sku == null ? "olap-blank" : undefined}>{r.sku ?? "–"}</td> : null}
                    {level !== "product" ? <td className="r">{fmtInt(r.products)}</td> : null}
                    <td className="r">{fmtInt(r.on_hand)}</td>
                    <td className="r">{fmtInt(r.units_sold_30d)}</td>
                    <td className={`r${r.days_of_inventory == null ? " muted" : ""}`}>{fmtDays(r.days_of_inventory)}</td>
                    <td className="r">{fmtInt(r.out_of_stock)}</td>
                    <td className="r">{fmtInt(r.low_stock)}</td>
                    <td>{r.snapshot_date}</td>
                  </tr>
                ))}
                <tr className="olap-grand">
                  <td className="olap-total-label">Total</td>
                  {level !== "organization" ? <td /> : null}
                  {level === "product" ? <td /> : null}
                  {level === "product" ? <td /> : null}
                  {level !== "product" ? <td className="r">{fmtInt(t.products)}</td> : null}
                  <td className="r">{fmtInt(t.on_hand)}</td>
                  <td className="r">{fmtInt(t.units_sold_30d)}</td>
                  <td className="r">{fmtDays(t.days_of_inventory)}</td>
                  <td className="r">{fmtInt(t.out_of_stock)}</td>
                  <td className="r">{fmtInt(t.low_stock)}</td>
                  <td />
                </tr>
              </tbody>
            </table>
          </div>
          {drillKey ? <p className="muted small">Click a value with an arrow to drill down one level. The total row comes from the database.</p> : null}
        </>
      )}
    </>
  );
}

function RunHistory({ rows, note, loading, onRefresh, source }) {
  return (
    <section className="card olap-report" aria-label="Run history">
      <div className="olap-report-head">
        <div>
          <h2>Run history</h2>
          <span className="muted small">
            {source === "demo"
              ? "Demo runs are kept in this browser tab only and are not saved."
              : "The latest 20 runs by anyone, newest first. Times are Asia/Manila."}
          </span>
        </div>
        {source !== "demo" ? (
          <button type="button" className="ghost olap-small-btn" onClick={onRefresh} disabled={loading}>
            <RefreshCw size={14} aria-hidden="true" /> Refresh
          </button>
        ) : null}
      </div>
      {note ? <p className="muted small">{note}</p> : null}
      {rows.length === 0 ? (
        !note ? <p className="muted small">{loading ? "Loading…" : "No report has been run yet."}</p> : null
      ) : (
        <div className="scroll">
          <table className="olap-table">
            <thead>
              <tr>
                <th scope="col">When</th>
                <th scope="col">Report</th>
                <th scope="col">Run by</th>
                <th scope="col">Scope</th>
                <th scope="col">Dates</th>
                <th scope="col">Status</th>
                <th scope="col" className="r">Rows</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.run_id}>
                  <td>{historyTime(r.run_at)}</td>
                  <td>{r.report_name}</td>
                  <td className={r.run_by_name ? undefined : "olap-blank"}>{r.run_by_name || "Unknown user"}</td>
                  <td>{r.org_code || "All organizations"}</td>
                  <td>{r.date_from ? `${r.date_from} to ${r.date_to}` : "Latest snapshot"}</td>
                  <td className={r.status === "failed" ? "error" : undefined}>{STATUS_LABEL[r.status] || r.status}</td>
                  <td className="r">{r.row_count == null ? "–" : Number(r.row_count).toLocaleString("en-US")}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}

// api(name, args) -> Promise<{ data, error }> calls an api-schema function; select(view, build) reads an api view.
// Warehouse runs are saved in app.report_run; demo runs never touch the database, except the export log.
export default function ReadyReports({ run, runStock, api, select, today, source, demoOrgs, onOpen, onUseDemo }) {
  const [dates, setDates] = useState({ from: addDays(today, -364), to: today });
  const [org, setOrg] = useState("");
  const [orgs, setOrgs] = useState([]);
  const [outs, setOuts] = useState({}); // report id -> { status, data, pivot, error, state } (stock: stockState, crumbs, label)
  const [notes, setNotes] = useState({}); // report id -> export note
  const [busy, setBusy] = useState({}); // report id -> export being recorded
  const [missing, setMissing] = useState(false);
  const [history, setHistory] = useState({ rows: [], note: null, loading: false });
  const demoRuns = useRef([]);

  // a change of data source starts the tab over
  useEffect(() => {
    setOuts({});
    setNotes({});
    setOrg("");
    setMissing(false);
  }, [source]);

  useEffect(() => {
    if (source === "demo") {
      setOrgs(demoOrgs.map((code) => ({ code, name: code })));
      return undefined;
    }
    let live = true;
    select("v_organizations", (q) => q.select("org_code,org_name,is_active").order("org_code")).then(({ data, error }) => {
      if (live) setOrgs(error ? [] : (data || []).filter((o) => o.is_active !== false).map((o) => ({ code: o.org_code, name: o.org_name })));
    });
    return () => {
      live = false;
    };
  }, [source, select, demoOrgs]);

  const loadHistory = useCallback(async () => {
    if (source === "demo") {
      setHistory({ rows: [...demoRuns.current], note: null, loading: false });
      return;
    }
    setHistory((h) => ({ ...h, loading: true }));
    const { data, error } = await select("v_report_runs", (q) =>
      q
        .select("run_id,report_code,report_name,run_by_name,org_code,date_from,date_to,status,row_count,run_at")
        .order("run_at", { ascending: false })
        .limit(20)
    );
    setHistory(error ? { rows: [], note: explainHistoryError(error, "load"), loading: false } : { rows: data || [], note: null, loading: false });
  }, [source, select]);

  useEffect(() => {
    loadHistory();
  }, [loadHistory]);

  // "Save the run in history: who, when, scope" comes before the run (23.7); the outcome is written after it.
  const startRun = async (report, state) => {
    const args = runStartArgs({
      reportCode: report.code,
      orgCode: org || null,
      dateFrom: state ? state.dateFrom : null,
      dateTo: state ? state.dateTo : null,
    });
    if (source === "demo") {
      const entry = {
        run_id: `demo-${Date.now()}-${demoRuns.current.length}`,
        report_code: report.code,
        report_name: report.name,
        run_by_name: "You (demo)",
        org_code: args.p_org_code,
        date_from: args.p_date_from,
        date_to: args.p_date_to,
        status: "running",
        row_count: null,
        run_at: new Date().toISOString(),
      };
      demoRuns.current = [entry, ...demoRuns.current].slice(0, 20);
      return { id: entry.run_id, note: null };
    }
    const { data, error } = await api("report_run_start", args);
    return error ? { id: null, note: explainHistoryError(error) } : { id: data, note: null };
  };
  const finishRun = async (runId, outcome) => {
    if (!runId) return;
    if (source === "demo") {
      demoRuns.current = demoRuns.current.map((r) =>
        r.run_id === runId ? { ...r, status: outcome.ok ? "ready" : "failed", row_count: outcome.ok ? outcome.rowCount : null } : r
      );
      return;
    }
    await api("report_run_finish", runFinishArgs(runId, outcome));
  };

  const runReport = async (report) => {
    const state = reportState(report, dates, today, org || null);
    setOuts((o) => ({ ...o, [report.id]: { status: "loading", state } }));
    setNotes((n) => ({ ...n, [report.id]: null }));
    const started = await startRun(report, state);
    if (started.note) setHistory((h) => ({ ...h, note: started.note }));
    try {
      let out;
      let rowCount;
      if (report.pivot) {
        const rowDims = state.dimensions.filter((d) => d !== report.pivot.colDim);
        const data = await run(buildPivotRequest(state, rowDims, report.pivot.colDim));
        const pivot = buildPivot(data, rowDims, report.pivot.colDim, report.pivot.measure);
        out = { status: "ready", data, pivot, state };
        rowCount = pivot.rows.length;
      } else {
        let data = await run(buildRequest(state));
        if (report.share) data = addChannelShare(data);
        out = { status: "ready", data, state };
        rowCount = data.row_count;
      }
      setOuts((o) => ({ ...o, [report.id]: out }));
      await finishRun(started.id, { ok: true, rowCount });
    } catch (e) {
      const error = explainError(e);
      if (error.kind === "missing") setMissing(true);
      setOuts((o) => ({ ...o, [report.id]: { status: "error", error, state } }));
      await finishRun(started.id, { ok: false, reason: error.text });
    }
    if (!started.note) loadHistory();
  };

  // The stock report: Run starts a recorded run at the organization level; drilling and rolling back are moves
  // inside that run, so they are not new history entries.
  const runStockLevel = async (report, stockState, crumbs, label, record) => {
    setOuts((o) => ({ ...o, [report.id]: { status: "loading", stockState, crumbs, label } }));
    setNotes((n) => ({ ...n, [report.id]: null }));
    const started = record ? await startRun(report, null) : { id: null, note: null };
    if (started.note) setHistory((h) => ({ ...h, note: started.note }));
    try {
      const data = await runStock(stockRequest(stockState, org || null));
      setOuts((o) => ({ ...o, [report.id]: { status: "ready", data, stockState, crumbs, label } }));
      await finishRun(started.id, { ok: true, rowCount: data.row_count });
    } catch (e) {
      const error = explainError(e, "stock");
      if (error.kind === "missing") setMissing(true);
      setOuts((o) => ({ ...o, [report.id]: { status: "error", error, stockState, crumbs, label } }));
      await finishRun(started.id, { ok: false, reason: error.text });
    }
    if (record && !started.note) loadHistory();
  };
  const startStock = (report) => runStockLevel(report, { level: "organization", filters: {} }, [], org || "All organizations", true);
  const drillStock = (report, row) => {
    const cur = outs[report.id];
    const next = stockDrill(cur.stockState, row);
    if (!next) return;
    const label = next.level === "category" ? row.organization : `${row.organization} · ${row.category ?? "(blank)"}`;
    runStockLevel(report, next, [...cur.crumbs, { label: cur.label, stockState: cur.stockState }], label, false);
  };
  const backStock = (report, i) => {
    const cur = outs[report.id];
    runStockLevel(report, cur.crumbs[i].stockState, cur.crumbs.slice(0, i), cur.crumbs[i].label, false);
  };

  // FR-28 / 23.12: more than 20,000 rows is refused, and the audit entry is written before the file is handed over.
  const exportFile = async (report, { rowCount, makeCsv, request, level, filters, view, pivotColumns }) => {
    const tooBig = exportTooLarge(rowCount);
    if (tooBig) {
      setNotes((n) => ({ ...n, [report.id]: { kind: "error", text: tooBig } }));
      return;
    }
    const csv = makeCsv();
    const name = fileName(source, report, today);
    setBusy((b) => ({ ...b, [report.id]: true }));
    const res = await recordExport(
      api,
      exportArgs({ screen: "ready_report", reportCode: report.code, rowCount: csvDataRows(csv), source, fileName: name, view, request, level, filters, pivotColumns })
    );
    setBusy((b) => ({ ...b, [report.id]: false }));
    if (!res.ok) {
      setNotes((n) => ({ ...n, [report.id]: { kind: "error", text: res.message } }));
      return;
    }
    setNotes((n) => ({ ...n, [report.id]: res.note ? { kind: "note", text: res.note } : null }));
    download(csv, name);
  };
  const exportOlap = (report, { data, pivot, state }) => {
    const rowDims = pivot ? state.dimensions.filter((d) => d !== report.pivot.colDim) : null;
    exportFile(report, {
      rowCount: pivot ? pivot.rows.length : (data.rows || []).length,
      makeCsv: () => rowsToCsv(report, state, data, pivot),
      request: pivot ? buildPivotRequest(state, rowDims, report.pivot.colDim) : buildRequest(state),
      view: pivot ? "pivot" : "table",
      pivotColumns: pivot ? [report.pivot.colDim] : undefined,
    });
  };
  const exportStock = (report, data) => {
    const { header, rows } = stockCsvRows(data);
    exportFile(report, { rowCount: rows.length, makeCsv: () => toCsv(header, rows), level: data.level, filters: data.filters, view: "table" });
  };

  return (
    <>
      <section className="card olap-builder" aria-label="Report dates and scope">
        <div className="olap-row">
          <label className="olap-inline">From
            <input type="date" value={dates.from} max={dates.to} onChange={(e) => setDates((d) => ({ ...d, from: e.target.value }))} />
          </label>
          <label className="olap-inline">To
            <input type="date" value={dates.to} min={dates.from} onChange={(e) => setDates((d) => ({ ...d, to: e.target.value }))} />
          </label>
          <label className="olap-inline">Scope
            <select value={org} onChange={(e) => setOrg(e.target.value)}>
              <option value="">All organizations</option>
              {orgs.map((o) => (
                <option key={o.code} value={o.code}>
                  {o.name && o.name !== o.code ? `${o.code} · ${o.name}` : o.code}
                </option>
              ))}
            </select>
          </label>
          <span className="muted small">Each report runs through the same query as the Explorer. Open one in the Explorer to keep drilling.</span>
        </div>
        <p className="muted small">Every run is saved in the run history below, with who ran it, when and for which scope.</p>
        {missing && source !== "demo" && onUseDemo ? (
          <p>
            The warehouse cannot run some reports yet.{" "}
            <button type="button" className="olap-small-btn" onClick={onUseDemo}>Use demo data</button>
          </p>
        ) : null}
      </section>

      <div className="olap-reports">
        {REPORTS.filter((r) => DEMO_ENABLED || !r.unavailable).map((r) => {
          const out = outs[r.id];
          const state = r.stock ? null : reportState(r, dates, today, org || null);
          return (
            <section key={r.id} className="card olap-report" aria-label={r.name}>
              <div className="olap-report-head">
                <div>
                  <h2>{r.name}</h2>
                  <span className="olap-tag">{r.operation}</span>
                  {r.lastQuarter ? <span className="muted small"> · last full quarter</span> : null}
                  {r.stock ? <span className="muted small"> · latest stock snapshot, the dates above do not apply</span> : null}
                </div>
                <div className="olap-row">
                  {!r.needs ? (
                    <button type="button" className="olap-small-btn" onClick={() => (r.stock ? startStock(r) : runReport(r))}>
                      <Play size={14} aria-hidden="true" /> Run
                    </button>
                  ) : null}
                  {!r.stock ? (
                    <button type="button" className="ghost olap-small-btn" onClick={() => onOpen(state, r.pivot)}>
                      <SquareArrowOutUpRight size={14} aria-hidden="true" /> Open in Explorer
                    </button>
                  ) : null}
                </div>
              </div>
              {r.needs ? <p className="muted small">{r.needs}</p> : null}
              {out && r.stock ? (
                <StockResult
                  out={out}
                  note={notes[r.id]}
                  busy={busy[r.id]}
                  onDrill={(row) => drillStock(r, row)}
                  onBack={(i) => backStock(r, i)}
                  onExport={(data) => exportStock(r, data)}
                />
              ) : out ? (
                <ReportResult report={r} state={out.state} out={out} note={notes[r.id]} busy={busy[r.id]} onExport={(x) => exportOlap(r, x)} />
              ) : null}
            </section>
          );
        })}
        <RunHistory rows={history.rows} note={history.note} loading={history.loading} onRefresh={loadHistory} source={source} />
      </div>
    </>
  );
}
