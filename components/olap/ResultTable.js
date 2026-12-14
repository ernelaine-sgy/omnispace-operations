"use client";

import { ChevronRight } from "lucide-react";
import { cellKind, cellText, dimLabel, formatMeasure, isGrandTotalRow, isSubtotalRow, measureInfo, nextLevel } from "../../lib/olap";

const fmtExtra = (v) => (v == null ? "–" : `${Number(v).toFixed(1)}%`);

// The result as the database returned it. Subtotal rows are marked by their GROUPING() flags, never by a NULL (FR-26).
// onDrill(dim, value) is offered on values that have a finer level; omit it to show a read-only table.
export default function ResultTable({ result, dims, mode, measures, extraColumns = [], onDrill }) {
  const rows = result?.rows || [];
  return (
    <div className="scroll">
      <table className="olap-table">
        <thead>
          <tr>
            {dims.length === 0 ? <th scope="col">Scope</th> : null}
            {dims.map((d) => (
              <th key={d} scope="col">
                {dimLabel(d)}
              </th>
            ))}
            {measures.map((m) => (
              <th key={m} scope="col" className="r">
                {measureInfo(m).label}
                {measureInfo(m).cost ? <span className="olap-th-note">costed lines</span> : null}
              </th>
            ))}
            {extraColumns.map((c) => (
              <th key={c.key} scope="col" className="r">
                {c.label}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r, i) => {
            const sub = isSubtotalRow(r, dims, mode);
            const grand = isGrandTotalRow(r, dims, mode);
            return (
              <tr key={i} className={grand ? "olap-grand" : sub ? "olap-subtotal" : undefined}>
                {dims.length === 0 ? <td>Company</td> : null}
                {dims.map((d) => {
                  const kind = cellKind(r, d, mode);
                  const text = cellText(r, d, mode);
                  const finer = nextLevel(d);
                  if (kind === "value" && finer && onDrill) {
                    return (
                      <td key={d}>
                        <button
                          type="button"
                          className="olap-drill"
                          onClick={() => onDrill(d, String(r[d]))}
                          title={`Drill down: ${text} by ${dimLabel(finer).toLowerCase()}`}
                        >
                          {text}
                          <ChevronRight size={14} aria-hidden="true" />
                        </button>
                      </td>
                    );
                  }
                  return (
                    <td key={d} className={kind === "blank" ? "olap-blank" : kind === "total" ? "olap-total-label" : undefined}>
                      {text}
                    </td>
                  );
                })}
                {measures.map((m) => (
                  <td key={m} className={`r${r[m] == null ? " muted" : ""}`}>
                    {formatMeasure(m, r[m])}
                  </td>
                ))}
                {extraColumns.map((c) => (
                  <td key={c.key} className="r">
                    {fmtExtra(r[c.key])}
                  </td>
                ))}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
