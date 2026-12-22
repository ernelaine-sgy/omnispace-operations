"use client";

// Top 10 customers of the last 30 days for the System Dashboard (Super Admins). Reads api.top_customers_v1, which
// returns pseudonyms only (migration 60) and records each Super Admin read in the activity log, so this card reads
// once when the page opens rather than on every live refresh. The full view is BI Analytics, Customers tab.

import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import { Lock } from "lucide-react";
import { addDays, apiRpc, explainApiError, manilaToday } from "../lib/platform";
import { countFmt, displayMoney } from "../lib/format";
import { RESTRICTED_NOTE, coverageNotes, customerRows, demoTopCustomers } from "../lib/topCustomers.js";
import { Badge, CardHead } from "./ui";

export default function TopCustomersCard({ source }) {
  const range = useMemo(() => {
    const to = addDays(manilaToday(), -1);
    return { from: addDays(to, -29), to };
  }, []);
  const [state, setState] = useState({ status: "loading", data: null, error: null });

  useEffect(() => {
    let cancelled = false;
    (async () => {
      if (source === "demo") {
        setState({ status: "ready", data: demoTopCustomers({ role: "super_admin", from: range.from, to: range.to, limit: 10 }), error: null });
        return;
      }
      try {
        const data = await apiRpc("top_customers_v1", { p_from: range.from, p_to: range.to, p_org_codes: null, p_limit: 10 });
        if (!cancelled) setState({ status: "ready", data, error: null });
      } catch (err) {
        if (!cancelled) setState({ status: "error", data: null, error: explainApiError(err, "Top customers") });
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [source, range]);

  const rows = customerRows(state.data);
  const notes = coverageNotes(state.data);

  return (
    <section className="card">
      <CardHead
        title="Top customers, last 30 days"
        subtitle="Highest net sales after returns, by pseudonymized customer ID and masked name"
        action={
          <Link className="btn btn-ghost" href="/bi-analytics?tab=Customers">
            Open Customers
          </Link>
        }
      />
      {state.status === "loading" ? <p className="muted small">Loading top customers…</p> : null}
      {state.status === "error" ? <p className="error small">{state.error?.text || "Could not load top customers."}</p> : null}
      {state.status === "ready" ? (
        rows.length ? (
          <div className="table-wrap" role="region" aria-label="Top customers, last 30 days" tabIndex={0}>
            <table>
              <thead>
                <tr>
                  <th scope="col">#</th>
                  <th scope="col">Customer ID</th>
                  <th scope="col">Name</th>
                  <th scope="col">Organization</th>
                  <th scope="col" className="r">Spending</th>
                  <th scope="col" className="r">Orders</th>
                  <th scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.key}>
                    <td>{r.rank}</td>
                    <th scope="row">{r.label}</th>
                    <td>{r.name || <span className="muted">Not sent</span>}</td>
                    <td>{r.orgName}</td>
                    <td className="r">{displayMoney(r.net)}</td>
                    <td className="r">{countFmt(r.orders)}</td>
                    <td>
                      <Badge tone={r.status === "Active" ? "success" : "neutral"}>{r.status || "Unknown"}</Badge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p className="muted small">No identified customers to list for the last 30 days.</p>
        )
      ) : null}
      {state.status === "ready" && notes.length ? <p className="muted small mt-3">{notes.join(" ")}</p> : null}
      <p className="muted small mt-3">
        <Lock size={14} aria-hidden="true" /> {RESTRICTED_NOTE}
      </p>
    </section>
  );
}
