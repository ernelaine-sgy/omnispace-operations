"use client";

import { dimLabel, formatMeasure } from "../../lib/olap";

// Rows: the row dimensions with their subtotals; columns: the column dimension's values and a Total column.
// Every number, totals included, is a row of the database's CUBE result.
export default function PivotTable({ pivot }) {
  const { columns, rows, rowDims, measure } = pivot;
  return (
    <div className="scroll">
      <table className="olap-table">
        <thead>
          <tr>
            {rowDims.map((d) => (
              <th key={d} scope="col">
                {dimLabel(d)}
              </th>
            ))}
            {columns.map((c) => (
              <th key={c.key} scope="col" className={`r${c.kind === "total" ? " olap-total-col" : ""}${c.kind === "blank" ? " olap-blank" : ""}`}>
                {c.label}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => {
            const grand = r.level === 0;
            const sub = r.level < rowDims.length;
            return (
              <tr key={r.key} className={grand ? "olap-grand" : sub ? "olap-subtotal" : undefined}>
                {r.labels.map((l, i) => (
                  <td key={i} className={l.kind === "blank" ? "olap-blank" : l.kind === "total" ? "olap-total-label" : undefined}>
                    {l.kind === "total"
                      ? i === r.level
                        ? grand
                          ? "Grand total"
                          : `Subtotal`
                        : ""
                      : l.kind === "blank"
                        ? "(blank)"
                        : String(l.value)}
                  </td>
                ))}
                {columns.map((c) => (
                  <td key={c.key} className={`r${c.kind === "total" ? " olap-total-col" : ""}${r.cells[c.key] == null ? " muted" : ""}`}>
                    {c.key in r.cells ? formatMeasure(measure, r.cells[c.key]) : "–"}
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
