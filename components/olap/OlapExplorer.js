"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ArrowLeftRight, ArrowUp, Bookmark, Download, FlaskConical, Pencil, Plus, Trash2, X } from "lucide-react";
import PageHeader from "../PageHeader";
import { DEMO_ENABLED } from "../../lib/config";
import { getSupabase } from "../../lib/supabase";
import { EXPORT_NOT_AUDITED, apiRpc, apiSelect, logExportEvent } from "../../lib/platform";
import {
  DIMENSIONS,
  LIMITS,
  MODES,
  PIVOT_MAX_DIMENSIONS,
  addDays,
  buildPivot,
  buildPivotRequest,
  buildRequest,
  canRollUp,
  chartSeries,
  describeFilter,
  dimLabel,
  drillDown,
  drillFromCompany,
  explainError,
  manilaToday,
  measureInfo,
  measureLabel,
  parentLevel,
  pivotCsv,
  rollUp,
  setFilter,
  tableCsv,
  validateState,
  withCoverage,
} from "../../lib/olap";
import { generateDemoLines, runDemoOlap } from "../../lib/olapDemo";
import BarChart from "./BarChart";
import FilterPicker from "./FilterPicker";
import PivotTable from "./PivotTable";
import ReadyReports from "./ReadyReports";
import ResultTable from "./ResultTable";

const MEASURE_GROUPS = [
  { label: "Sales", keys: ["net_sales", "gross_sales", "discounts", "taxes", "shipping", "total_collected"] },
  { label: "Volume", keys: ["orders", "units", "lines", "avg_order_value"] },
  { label: "Cost (costed lines only)", keys: ["cogs", "gross_profit", "gross_margin_pct", "cost_coverage_pct"] },
];
const DIM_GROUPS = [...new Set(DIMENSIONS.map((d) => d.group))];

// Ranges end yesterday (Asia/Manila), like the dashboards: a half-finished today would make the numbers differ.
export function defaultState(today) {
  const end = addDays(today, -1);
  return {
    dimensions: ["organization", "month"],
    measures: ["net_sales", "orders"],
    mode: "group",
    dateFrom: addDays(end, -364),
    dateTo: end,
    filters: {},
    limit: 1000,
  };
}

export function downloadCsv(name, text) {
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

// The data source: the warehouse's api.olap, or the made-up demo dataset run by the same rules in the browser.
function useOlapRunner(source, today) {
  const demoLines = useMemo(() => (source === "demo" ? generateDemoLines({ endDate: today }) : null), [source, today]);
  return useCallback(
    async (request) => {
      if (source === "demo") return runDemoOlap(demoLines, request);
      const { data, error } = await getSupabase().schema("api").rpc("olap", request);
      if (error) throw error;
      return data;
    },
    [source, demoLines]
  );
}

function SourceBar({ source, setSource }) {
  return (
    <div className="olap-source">
      {DEMO_ENABLED ? (
      <div className="olap-seg" role="radiogroup" aria-label="Data source">
        <button type="button" role="radio" aria-checked={source === "warehouse"} className={source === "warehouse" ? "on" : ""} onClick={() => setSource("warehouse")}>
          Warehouse
        </button>
        <button type="button" role="radio" aria-checked={source === "demo"} className={source === "demo" ? "on" : ""} onClick={() => setSource("demo")}>
          Demo data
        </button>
      </div>
      ) : null}
      <span className="muted small">Amounts in PHP · dates in Asia/Manila · completed sales after discounts, before returns</span>
    </div>
  );
}

function DemoBanner() {
  if (!DEMO_ENABLED) return null;
  return (
    <div className="olap-demo" role="note">
      <FlaskConical size={18} aria-hidden="true" />
      <span>
        <strong>Demo data.</strong> These are made-up sales for practice and review, generated in your browser. They are not from
        ProSportsGear PH, KpopHAVEN PH or ZPU Computers PH, and nothing is saved.
      </span>
    </div>
  );
}

export default function OlapExplorer({ initialTab = "explorer" }) {
  const today = useMemo(() => manilaToday(), []);
  const yesterday = addDays(today, -1);
  const [tab, setTab] = useState(initialTab === "reports" ? "reports" : "explorer");
  const [source, setSource] = useState("warehouse");
  const run = useOlapRunner(source, today);

  const [state, setState] = useState(() => defaultState(today));
  const [crumbs, setCrumbs] = useState([]); // drill history: [{ label, state }] where state is the view before the drill
  const [view, setView] = useState("table");
  const [pivotCol, setPivotCol] = useState(null);
  const [pivotMeasure, setPivotMeasure] = useState(null);
  const [picker, setPicker] = useState(null); // null | { dim }
  const [savedQueries, setSavedQueries] = useState([]);
  const [saveTitle, setSaveTitle] = useState("");

  useEffect(() => {
    if (source === "demo") return;
    apiSelect("v_saved_olap_queries", { order: "updated_at", ascending: false, limit: 30 })
      .then((rows) => setSavedQueries(rows || []))
      .catch(() => {});
  }, [source]);

  async function handleSaveQuery(e) {
    e.preventDefault();
    if (!saveTitle.trim()) return;
    const spec = { state, view, pivotCol, pivotMeasure };
    if (source === "demo") {
      setSavedQueries((q) => [{ query_id: Date.now(), title: saveTitle.trim(), query_spec: spec }, ...q]);
      setSaveTitle("");
      return;
    }
    try {
      await apiRpc("save_olap_query", { p_title: saveTitle.trim(), p_query_spec: spec, p_is_shared: true });
      setSaveTitle("");
      const rows = await apiSelect("v_saved_olap_queries", { order: "updated_at", ascending: false, limit: 30 });
      setSavedQueries(rows || []);
    } catch {
      // ignore if migration 44 not applied yet
    }
  }

  async function handleDeleteSaved(id) {
    if (source === "demo") {
      setSavedQueries((q) => q.filter((x) => x.query_id !== id));
      return;
    }
    try {
      await apiRpc("delete_olap_query", { p_query_id: id });
      setSavedQueries((q) => q.filter((x) => x.query_id !== id));
    } catch {
      // ignore
    }
  }

  async function handleRenameSaved(item) {
    const nextTitle = window.prompt("Rename saved query:", item.title || "");
    if (!nextTitle || !nextTitle.trim() || nextTitle.trim() === item.title) return;
    const trimmed = nextTitle.trim();
    if (source === "demo") {
      setSavedQueries((q) => q.map((x) => (x.query_id === item.query_id ? { ...x, title: trimmed } : x)));
      return;
    }
    try {
      await apiRpc("rename_olap_query", { p_query_id: item.query_id, p_title: trimmed });
      setSavedQueries((q) => q.map((x) => (x.query_id === item.query_id ? { ...x, title: trimmed } : x)));
    } catch {
      // ignore
    }
  }

  function applySavedQuery(q) {
    const spec = q.query_spec || {};
    if (spec.state) {
      setCrumbs([]);
      setState(spec.state);
    }
    if (spec.view) setView(spec.view);
    if (spec.pivotCol) setPivotCol(spec.pivotCol);
    if (spec.pivotMeasure) setPivotMeasure(spec.pivotMeasure);
  }
  // res.query is the query the data answers (it can lag behind the builder while a new one runs)
  const [res, setRes] = useState({ status: "idle", data: null, error: null, query: null });
  const [auditWarn, setAuditWarn] = useState(false);
  const seq = useRef(0);

  // A manual change to the builder starts a new path, so the drill breadcrumb is cleared.
  const edit = (fn) => {
    setCrumbs([]);
    setState((s) => fn(s));
  };

  const problems = validateState(state);
  const dims = state.dimensions;
  const pivotPossible = dims.length >= 2 && dims.length <= PIVOT_MAX_DIMENSIONS;
  const showPivot = view === "pivot" && pivotPossible;
  const colDim = pivotPossible ? (dims.includes(pivotCol) ? pivotCol : dims[dims.length - 1]) : null;
  const rowDims = pivotPossible ? dims.filter((d) => d !== colDim) : [];
  const pMeasure = state.measures.includes(pivotMeasure) ? pivotMeasure : state.measures[0];

  const queryKey = JSON.stringify([state, showPivot, colDim, problems.length]);
  const query = useMemo(() => {
    if (problems.length) return null;
    if (showPivot) return { request: buildPivotRequest(state, rowDims, colDim), shape: { rowDims, colDim } };
    return { request: buildRequest(state), shape: null };
    // the key covers everything the query is built from
  }, [queryKey]);

  useEffect(() => {
    if (tab !== "explorer" || !query) return;
    const mine = ++seq.current;
    setRes((r) => ({ ...r, status: "loading" }));
    run(query.request)
      .then((data) => {
        if (mine === seq.current) setRes({ status: "ready", data, error: null, query });
      })
      .catch((e) => {
        if (mine === seq.current) setRes({ status: "error", data: null, error: explainError(e), query });
      });
  }, [query, run, tab]);

  const drill = (dim, value) => {
    const next = drillDown(state, dim, value);
    if (!next) return;
    setCrumbs((c) => [...c, { label: `${dimLabel(dim)}: ${value}`, state }]);
    setState(next);
  };
  const drillCompany = () => {
    const next = drillFromCompany(state);
    if (!next) return;
    setCrumbs((c) => [...c, { label: "Company: by organization", state }]);
    setState(next);
  };
  const backTo = (i) => {
    setState(crumbs[i].state);
    setCrumbs((c) => c.slice(0, i));
  };

  const openReport = (reportState, pivot) => {
    setCrumbs([]);
    setState(reportState);
    if (pivot) {
      setView("pivot");
      setPivotCol(pivot.colDim);
      setPivotMeasure(pivot.measure);
    } else setView("table");
    setTab("explorer");
  };

  const data = res.data;
  const shown = res.query?.request;
  const shape = res.query?.shape || null;
  const rDims = shown ? shown.p_dimensions : dims;
  const rMode = shown ? shown.p_mode : state.mode;
  const rMeasures = shown ? shown.p_measures : withCoverage(state.measures);
  const rMeasure = rMeasures.includes(pMeasure) ? pMeasure : rMeasures[0];
  const pivot = shape && data ? buildPivot(data, shape.rowDims, shape.colDim, rMeasure) : null;
  const series = !shape && data ? chartSeries(data, rDims, rMode, rMeasures[0]) : null;
  const empty = data && (data.rows || []).length === 0;
  const hasCost = rMeasures.some((m) => measureInfo(m).cost);
  const stale = res.status === "loading";

  const exportCsv = () => {
    if (!data) return;
    const text = pivot ? pivotCsv(pivot) : tableCsv(data, rDims, rMode, rMeasures);
    downloadCsv(`${source === "demo" ? "DEMO-" : ""}olap-explorer-${today}.csv`, text);
    if (source === "demo") return;
    // Every warehouse export is recorded in Activity Logs (database update 58); say so if it could not be.
    logExportEvent({
      screen: "olap_explorer",
      rowCount: (data.rows || []).length,
      details: { dimensions: rDims, measures: rMeasures, mode: rMode, from: state.dateFrom, to: state.dateTo, filters: state.filters || {} },
    }).then((logged) => setAuditWarn(!logged));
  };

  const unusedDims = DIMENSIONS.filter((d) => !dims.includes(d.key));

  return (
    <>
      <PageHeader title="OLAP Explorer" subtitle="Build custom sales reports — pick your metrics, how to group them, and a date range" />

      <div className="olap-tabs" role="tablist" aria-label="OLAP Explorer">
        <button type="button" role="tab" aria-selected={tab === "explorer"} className={tab === "explorer" ? "on" : ""} onClick={() => setTab("explorer")}>
          Explorer
        </button>
        <button type="button" role="tab" aria-selected={tab === "reports"} className={tab === "reports" ? "on" : ""} onClick={() => setTab("reports")}>
          Report Center
        </button>
      </div>

      <SourceBar source={source} setSource={setSource} />
      {source === "demo" ? <DemoBanner /> : null}

      {tab === "reports" ? (
        <ReadyReports run={run} today={today} source={source} onOpen={openReport} onUseDemo={DEMO_ENABLED ? () => setSource("demo") : null} />
      ) : (
        <>
          <section className="card olap-builder" aria-label="Query">
            <div className="olap-field">
              <h2>1. Measures <span className="muted small" style={{ fontWeight: 400 }}>— what numbers to calculate</span></h2>
              {MEASURE_GROUPS.map((g) => (
                <div key={g.label} className="olap-chipgroup">
                  <span className="muted small">{g.label}</span>
                  {g.keys.map((k) => {
                    const on = state.measures.includes(k);
                    return (
                      <button
                        key={k}
                        type="button"
                        aria-pressed={on}
                        className={`olap-chip${on ? " on" : ""}`}
                        onClick={() => edit((s) => ({ ...s, measures: on ? s.measures.filter((m) => m !== k) : [...s.measures, k] }))}
                      >
                        {measureLabel(k)}
                      </button>
                    );
                  })}
                </div>
              ))}
            </div>

            <div className="olap-field">
              <h2>2. Dimensions <span className="muted small" style={{ fontWeight: 400 }}>— how to group rows (drag-swap or roll up levels)</span></h2>
              <div className="olap-dims">
                {dims.length === 0 ? <span className="muted small">None: one row for the whole company.</span> : null}
                {dims.map((d, i) => (
                  <span key={d} className="olap-dim">
                    <span className="olap-dim-name">{dimLabel(d)}</span>
                    {i > 0 ? (
                      <button type="button" className="olap-mini" title="Move left" aria-label={`Move ${dimLabel(d)} left`}
                        onClick={() => edit((s) => { const a = [...s.dimensions]; [a[i - 1], a[i]] = [a[i], a[i - 1]]; return { ...s, dimensions: a }; })}>
                        <ArrowLeftRight size={13} aria-hidden="true" />
                      </button>
                    ) : null}
                    {canRollUp(d) ? (
                      <button type="button" className="olap-mini" title={d === "organization" ? "Roll up to the company" : `Roll up to ${dimLabel(parentLevel(d)).toLowerCase()}`}
                        aria-label={`Roll ${dimLabel(d)} up`} onClick={() => edit((s) => rollUp(s, d) || s)}>
                        <ArrowUp size={13} aria-hidden="true" />
                      </button>
                    ) : null}
                    <button type="button" className="olap-mini" title="Remove" aria-label={`Remove ${dimLabel(d)}`}
                      onClick={() => edit((s) => ({ ...s, dimensions: s.dimensions.filter((x) => x !== d) }))}>
                      <X size={13} aria-hidden="true" />
                    </button>
                  </span>
                ))}
                {dims.length < LIMITS.dimensions ? (
                  <select
                    aria-label="Add a dimension"
                    value=""
                    onChange={(e) => e.target.value && edit((s) => ({ ...s, dimensions: [...s.dimensions, e.target.value] }))}
                  >
                    <option value="">+ Add dimension</option>
                    {DIM_GROUPS.map((g) => (
                      <optgroup key={g} label={g}>
                        {unusedDims.filter((d) => d.group === g).map((d) => (
                          <option key={d.key} value={d.key}>{d.label}</option>
                        ))}
                      </optgroup>
                    ))}
                  </select>
                ) : (
                  <span className="muted small">At most {LIMITS.dimensions} dimensions.</span>
                )}
              </div>
            </div>

            <div className="olap-grid3">
              <div className="olap-field">
                <h2>3. Subtotals (Mode)</h2>
                <div className="olap-seg" role="radiogroup" aria-label="Subtotals mode">
                  {MODES.map((m) => {
                    const label = m.key === "group" ? "None" : m.key === "rollup" ? "Roll-up" : "All (Cube)";
                    return (
                      <button key={m.key} type="button" role="radio" aria-checked={state.mode === m.key} title={m.hint}
                        disabled={showPivot}
                        className={state.mode === m.key ? "on" : ""} onClick={() => edit((s) => ({ ...s, mode: m.key }))}>
                        {label}
                      </button>
                    );
                  })}
                </div>
                <p className="muted small">
                  {showPivot
                    ? "Pivot view always includes all row & column subtotals."
                    : state.mode === "group"
                      ? "Detail rows only (cleanest view)."
                      : `${MODES.find((m) => m.key === state.mode)?.hint} (affects table rows below, not the chart).`}
                </p>
              </div>
              <div className="olap-field">
                <h2>4. Dates</h2>
                <div className="olap-row">
                  <label className="olap-inline">From
                    <input type="date" value={state.dateFrom} max={state.dateTo} onChange={(e) => edit((s) => ({ ...s, dateFrom: e.target.value }))} />
                  </label>
                  <label className="olap-inline">To
                    <input type="date" value={state.dateTo} min={state.dateFrom} onChange={(e) => edit((s) => ({ ...s, dateTo: e.target.value }))} />
                  </label>
                </div>
                <div className="olap-row">
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, dateFrom: addDays(yesterday, -29), dateTo: yesterday }))}>Last 30 days</button>
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, dateFrom: addDays(yesterday, -364), dateTo: yesterday }))}>Last 12 months</button>
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, dateFrom: `${yesterday.slice(0, 4)}-01-01`, dateTo: yesterday }))}>This year</button>
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, dateFrom: `${Number(yesterday.slice(0, 4)) - 1}-01-01`, dateTo: `${Number(yesterday.slice(0, 4)) - 1}-12-31` }))}>Last year</button>
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, dateFrom: addDays(yesterday, -(LIMITS.days - 1)), dateTo: yesterday }))}>Last 5 years</button>
                </div>
                <p className="muted small">Complete days only, ending yesterday, as on the dashboards.</p>
              </div>
              <div className="olap-field">
                <h2>5. Filters</h2>
                <div className="olap-dims">
                  {Object.keys(state.filters).length === 0 ? <span className="muted small">No filters: every value counts.</span> : null}
                  {Object.entries(state.filters).map(([d, vals]) => (
                    <span key={d} className="olap-dim">
                      <button type="button" className="olap-link" title="Change this filter" onClick={() => setPicker({ dim: d })}>
                        {describeFilter(d, vals)}
                      </button>
                      <button type="button" className="olap-mini" aria-label={`Remove filter ${dimLabel(d)}`} title="Remove filter"
                        onClick={() => edit((s) => ({ ...s, filters: setFilter(s.filters, d, []) }))}>
                        <X size={13} aria-hidden="true" />
                      </button>
                    </span>
                  ))}
                  {!picker ? (
                    <button type="button" className="ghost olap-small-btn" onClick={() => setPicker({ dim: "" })}>
                      <Plus size={14} aria-hidden="true" /> Add filter
                    </button>
                  ) : null}
                </div>
                {Object.keys(state.filters).length ? (
                  <button type="button" className="olap-link" onClick={() => edit((s) => ({ ...s, filters: {} }))}>Reset filters</button>
                ) : null}
              </div>
            </div>
            {picker ? (
              <FilterPicker
                key={picker.dim || "new"}
                state={state}
                initialDim={picker.dim}
                run={run}
                onCancel={() => setPicker(null)}
                onApply={(d, vals) => {
                  edit((s) => ({ ...s, filters: setFilter(s.filters, d, vals) }));
                  setPicker(null);
                }}
              />
            ) : null}

            <div className="olap-row mt-3" style={{ gap: "8px", flexWrap: "wrap", alignItems: "center", borderTop: "1px solid var(--border, #e5e7eb)", paddingTop: "10px" }}>
              <span className="muted small"><Bookmark size={14} aria-hidden="true" style={{ verticalAlign: "text-bottom" }} /> Saved queries:</span>
              {savedQueries.map((q) => (
                <span key={q.query_id} className="olap-dim">
                  <button type="button" className="olap-link" onClick={() => applySavedQuery(q)}>{q.title}</button>
                  <button type="button" className="olap-mini" aria-label={`Rename ${q.title}`} onClick={() => handleRenameSaved(q)}>
                    <Pencil size={12} aria-hidden="true" />
                  </button>
                  <button type="button" className="olap-mini" aria-label={`Delete ${q.title}`} onClick={() => handleDeleteSaved(q.query_id)}>
                    <Trash2 size={12} aria-hidden="true" />
                  </button>
                </span>
              ))}
              <form onSubmit={handleSaveQuery} className="olap-row" style={{ gap: "6px" }}>
                <input type="text" placeholder="Save current query as…" value={saveTitle} onChange={(e) => setSaveTitle(e.target.value)} style={{ width: "170px" }} />
                <button type="submit" className="ghost olap-small-btn">Save</button>
              </form>
            </div>
          </section>

          {crumbs.length ? (
            <nav className="olap-crumbs" aria-label="Drill-down path">
              {crumbs.map((c, i) => (
                <span key={i}>
                  <button type="button" className="olap-link" onClick={() => backTo(i)} title="Roll back up to this view">
                    {i === 0 ? "Start" : crumbs[i - 1].label}
                  </button>
                  <span className="muted" aria-hidden="true"> › </span>
                </span>
              ))}
              <span aria-current="page">{crumbs[crumbs.length - 1].label}</span>
            </nav>
          ) : null}

          <section className="card" aria-label="Result" aria-busy={stale}>
            <div className="olap-toolbar">
              <div className="olap-seg" role="radiogroup" aria-label="View">
                <button type="button" role="radio" aria-checked={!showPivot} className={!showPivot ? "on" : ""} onClick={() => setView("table")}>Table and chart</button>
                <button type="button" role="radio" aria-checked={showPivot} className={showPivot ? "on" : ""} disabled={!pivotPossible}
                  title={pivotPossible ? "Rows against columns, with subtotals" : "Pivot needs 2 or 3 dimensions"} onClick={() => setView("pivot")}>Pivot</button>
              </div>
              {showPivot ? (
                <>
                  <label className="olap-inline">Columns
                    <select value={colDim} onChange={(e) => setPivotCol(e.target.value)}>
                      {dims.map((d) => <option key={d} value={d}>{dimLabel(d)}</option>)}
                    </select>
                  </label>
                  <button type="button" className="ghost olap-small-btn" onClick={() => setPivotCol(rowDims[0])} title="Swap rows and columns">
                    <ArrowLeftRight size={14} aria-hidden="true" /> Swap
                  </button>
                  <label className="olap-inline">Measure
                    <select value={pMeasure} onChange={(e) => setPivotMeasure(e.target.value)}>
                      {state.measures.map((m) => <option key={m} value={m}>{measureLabel(m)}</option>)}
                    </select>
                  </label>
                </>
              ) : !dims.includes("organization") && dims.length < LIMITS.dimensions ? (
                <button type="button" className="ghost olap-small-btn" onClick={drillCompany}>Drill: company to organizations</button>
              ) : null}
              <span className="olap-spacer" />
              {data && !empty ? (
                <button type="button" className="ghost olap-small-btn" onClick={exportCsv} title={`CSV of the table on screen, at most ${LIMITS.csvRows.toLocaleString()} rows`}>
                  <Download size={14} aria-hidden="true" /> Export CSV
                </button>
              ) : null}
            </div>

            {auditWarn ? <p className="form-error small" role="status">{EXPORT_NOT_AUDITED}</p> : null}
            {problems.length ? (
              <div className="olap-empty">{problems.map((p) => <p key={p}>{p}</p>)}</div>
            ) : res.status === "error" ? (
              <div className="olap-empty">
                <p className={res.error.kind === "missing" ? undefined : "error"}>{res.error.text}</p>
                {res.error.kind === "missing" && source !== "demo" && DEMO_ENABLED ? (
                  <p>
                    Until it is applied you can explore the demo data, which runs the same rules.{" "}
                    <button type="button" className="olap-small-btn" onClick={() => setSource("demo")}>Explore demo data</button>
                  </p>
                ) : null}
              </div>
            ) : !data ? (
              <p className="muted">Loading…</p>
            ) : empty ? (
              <div className="olap-empty">
                <p><strong>No sales match this view.</strong></p>
                <p className="muted">Nothing was sold for these filters and dates. Widen the dates or remove a filter.</p>
              </div>
            ) : (
              <div className={stale ? "olap-stale" : undefined}>
                <p className="muted small olap-meta">
                  {pivot ? `${pivot.rows.length} rows × ${pivot.columns.length} columns` : `${data.row_count} rows`}
                  {rMode !== "group" ? " · subtotal rows are shaded and labelled All …" : ""}
                  {shape ? " · pivot totals come from the database (cube)" : ""}
                </p>
                {data.truncated ? (
                  <p className="olap-warn small">
                    Only the first {data.row_count.toLocaleString()} rows are shown{shape ? ", so some pivot cells and totals may be missing" : ""}. Narrow the dates, add a filter or remove a dimension.
                  </p>
                ) : null}
                {hasCost ? (
                  <p className="muted small">
                    Cost measures count only sale lines that have a cost. Cost coverage is the share of net sales those lines make up. “Not tracked” means no line in that row has a cost.
                  </p>
                ) : null}
                {pivot ? (
                  <>
                    <BarChart pivot={{ ...pivot, measure: rMeasure }} measure={rMeasure} />
                    <PivotTable pivot={pivot} />
                  </>
                ) : (
                  <>
                    {series && series.items.length > 1 ? (
                      <BarChart series={series} measure={rMeasures[0]} data={data} dims={rDims} mode={rMode} measures={rMeasures} />
                    ) : null}
                    <ResultTable result={data} dims={rDims} mode={rMode} measures={rMeasures} onDrill={stale ? undefined : drill} />
                    <p className="muted small">Click a value with an arrow to drill down one level. Use the breadcrumb or the up arrow on a dimension to roll back up.</p>
                  </>
                )}
              </div>
            )}
          </section>
        </>
      )}
    </>
  );
}
