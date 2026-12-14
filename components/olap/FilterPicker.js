"use client";

import { useEffect, useMemo, useState } from "react";
import { DIMENSIONS, buildValuesRequest, dimLabel, explainError, LIMITS } from "../../lib/olap";

// Slice (one value) or dice (several values, several dimensions). Values come from the warehouse through the same
// OLAP function, with the other filters applied, so parent filters narrow the choices (5.2 cascading filters).
export default function FilterPicker({ state, initialDim, run, onApply, onCancel }) {
  const [dim, setDim] = useState(initialDim || "");
  const [values, setValues] = useState({ status: "idle", list: [], error: "", truncated: false });
  const [picked, setPicked] = useState(() => new Set(initialDim ? state.filters[initialDim] || [] : []));
  const [query, setQuery] = useState("");

  useEffect(() => {
    if (!dim) return undefined;
    let cancelled = false;
    setValues({ status: "loading", list: [], error: "", truncated: false });
    run(buildValuesRequest(state, dim))
      .then((res) => {
        if (cancelled) return;
        const list = (res.rows || []).map((r) => r[dim]).filter((v) => v != null).map(String);
        setValues({ status: "ready", list, error: "", truncated: Boolean(res.truncated) });
      })
      .catch((e) => {
        if (!cancelled) setValues({ status: "error", list: [], error: explainError(e).text, truncated: false });
      });
    return () => {
      cancelled = true;
    };
    // state.filters and the dates decide the choices; the rest of the state does not
  }, [dim, run, state.dateFrom, state.dateTo, JSON.stringify(state.filters)]);

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    return q ? values.list.filter((v) => v.toLowerCase().includes(q)) : values.list;
  }, [values.list, query]);

  const toggle = (v) =>
    setPicked((prev) => {
      const next = new Set(prev);
      if (next.has(v)) next.delete(v);
      else if (next.size < LIMITS.filterValues) next.add(v);
      return next;
    });

  const groups = [...new Set(DIMENSIONS.map((d) => d.group))];
  return (
    <div className="olap-picker" role="group" aria-label="Filter">
      <div className="olap-row">
        <label className="olap-inline">
          Filter on
          <select
            value={dim}
            onChange={(e) => {
              setDim(e.target.value);
              setPicked(new Set(state.filters[e.target.value] || []));
              setQuery("");
            }}
          >
            <option value="">Choose a dimension…</option>
            {groups.map((g) => (
              <optgroup key={g} label={g}>
                {DIMENSIONS.filter((d) => d.group === g).map((d) => (
                  <option key={d.key} value={d.key}>
                    {d.label}
                  </option>
                ))}
              </optgroup>
            ))}
          </select>
        </label>
        {dim && values.list.length > 8 ? (
          <input type="search" placeholder="Search values" value={query} onChange={(e) => setQuery(e.target.value)} aria-label="Search values" />
        ) : null}
      </div>
      {dim ? (
        <div className="olap-values">
          {values.status === "loading" ? <p className="muted small">Loading {dimLabel(dim).toLowerCase()} values…</p> : null}
          {values.status === "error" ? <p className="error small">{values.error}</p> : null}
          {values.status === "ready" && values.list.length === 0 ? (
            <p className="muted small">No {dimLabel(dim).toLowerCase()} values have sales in this date range and these filters.</p>
          ) : null}
          {shown.map((v) => (
            <label key={v} className="olap-check">
              <input type="checkbox" checked={picked.has(v)} onChange={() => toggle(v)} />
              <span>{v}</span>
            </label>
          ))}
          {values.truncated ? <p className="muted small">Only the first {LIMITS.filterValues} values are listed. Narrow the other filters to see the rest.</p> : null}
        </div>
      ) : null}
      <div className="olap-row">
        <button type="button" disabled={!dim} onClick={() => onApply(dim, [...picked])}>
          {picked.size === 0 && dim && state.filters[dim] ? "Remove filter" : "Apply filter"}
        </button>
        <button type="button" className="ghost" onClick={onCancel}>
          Cancel
        </button>
        {picked.size ? <span className="muted small">{picked.size === 1 ? "Slice: one value" : `Dice: ${picked.size} values`}</span> : null}
      </div>
    </div>
  );
}
