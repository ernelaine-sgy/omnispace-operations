"use client";

// KPI Dictionary (Enterprise BI specification 07): every measure the screens use, with its definition, formula, grain,
// source, time basis, refresh, null rule, owner and approval status, read from reporting.metric_definition so the
// screens and this page can never disagree. Measures the stores cannot feed yet say which data is missing.

import { useEffect, useMemo, useState } from "react";
import { PageTitle, Badge } from "./ui";
import { apiSelect, explainApiError } from "../lib/platform";

const ADDITIVITY = { additive: "Adds up across organizations and days", semi_additive: "Adds up across products, not across days", non_additive: "Recomputed from totals, never added or averaged" };

export default function KpiDictionaryScreen() {
  const [state, setState] = useState({ status: "loading" });
  const [q, setQ] = useState("");
  useEffect(() => {
    apiSelect("v_metric_definitions", { order: "metric_name", ascending: true, limit: 200 })
      .then((rows) => setState({ status: "ready", rows }))
      .catch((error) => setState({ status: "error", error: explainApiError(error, "The KPI dictionary") }));
  }, []);
  const rows = useMemo(() => {
    const s = q.trim().toLowerCase();
    return (state.rows || []).filter((r) => !s || `${r.metric_name} ${r.definition} ${r.metric_code}`.toLowerCase().includes(s));
  }, [state.rows, q]);

  return (
    <>
      <PageTitle title="KPI Dictionary" subtitle="What each number means, how it is worked out, and who owns the definition." />
      {state.status === "error" ? (
        <p className={state.error?.kind === "missing" ? "info-banner" : "form-error"} role="alert">
          {state.error?.text}
        </p>
      ) : null}
      {state.status === "loading" ? <p className="muted">Loading definitions…</p> : null}
      {state.rows ? (
        <section className="card">
          <div className="toolbar">
            <label className="search">
              <span className="sr-only">Search measures</span>
              <input type="search" placeholder="Search measures" value={q} onChange={(e) => setQ(e.target.value)} />
            </label>
            <span className="result-count muted small">{rows.length} measures</span>
          </div>
          <p className="fine-print">
            Proposed definitions apply now and stay marked until Finance approves them (specification 07). Ratios are always worked out from summed
            amounts, never by averaging the organizations' own percentages.
          </p>
          <div className="dictionary">
            {rows.map((r) => (
              <article key={r.metric_code} className="dictionary-item" id={r.metric_code}>
                <header>
                  <h2>{r.metric_name}</h2>
                  <span className="insight-badges">
                    <Badge tone={r.status === "approved" ? "success" : "warning"}>{r.status === "approved" ? "Approved" : "Proposed"}</Badge>
                    {!r.available ? <Badge tone="neutral">Waiting for organization data</Badge> : null}
                    <Badge tone="info">{r.unit}</Badge>
                  </span>
                </header>
                <p>{r.definition}</p>
                {!r.available ? <p className="health-warn small">Missing: {r.missing_data}</p> : null}
                <dl className="dictionary-facts">
                  <div>
                    <dt>Formula</dt>
                    <dd>
                      <code>{r.formula}</code>
                    </dd>
                  </div>
                  <div>
                    <dt>Grain</dt>
                    <dd>{r.grain}</dd>
                  </div>
                  <div>
                    <dt>Source</dt>
                    <dd>{r.source}</dd>
                  </div>
                  <div>
                    <dt>Time basis</dt>
                    <dd>{r.time_basis}</dd>
                  </div>
                  <div>
                    <dt>Refresh</dt>
                    <dd>{r.refresh}</dd>
                  </div>
                  <div>
                    <dt>When empty</dt>
                    <dd>{r.null_rule}</dd>
                  </div>
                  <div>
                    <dt>Adding up</dt>
                    <dd>{ADDITIVITY[r.additivity]}</dd>
                  </div>
                  <div>
                    <dt>Owner</dt>
                    <dd>{r.owner}</dd>
                  </div>
                </dl>
              </article>
            ))}
          </div>
        </section>
      ) : null}
    </>
  );
}
