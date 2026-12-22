"use client";

// The Customers tab of BI Analytics: the top 10 customers for the period, across all organizations and for each
// organization, with every detail the caller's role may see. api.top_customers_v1 shapes the answer by role in the
// database (migrations 60 to 62), so this screen cannot show more than the privacy rules allow: Executives get ranked
// rows with masked names (E******** S*); Super Admins get pseudonymized account details and the masked name. The rules
// themselves live in the database, not here.

import { useEffect, useMemo, useState } from "react";
import { Repeat, ShieldCheck, Trophy, Users } from "lucide-react";
import { useAuth } from "../lib/auth";
import { apiRpc, explainApiError } from "../lib/platform";
import { countFmt, displayMoney, pctValue } from "../lib/format";
import { RESTRICTED_NOTE, coverageNotes, customerRows, demoTopCustomers, groupCount } from "../lib/topCustomers.js";
import { Badge, Breakdown, CardHead, Kpi, MetricList, seriesClass } from "./ui";

const LIMIT = 10;

function CustomerTable({ result, label, showOrg = true }) {
  const rows = customerRows(result);
  const admin = result?.role === "super_admin";
  const money = (v) => (v == null ? "N/A" : displayMoney(v));
  if (!rows.length) return <p className="muted small">No identified customers to list for this period.</p>;
  const unnamed = rows.some((r) => !r.name);
  return (
    <div className="table-wrap" tabIndex={0} role="region" aria-label={label}>
      <table>
        <thead>
          <tr>
            <th scope="col">#</th>
            <th scope="col">{admin ? "Customer ID" : "Customer"}</th>
            {admin ? <th scope="col">Name</th> : null}
            {showOrg ? <th scope="col">Organization</th> : null}
            <th scope="col" className="r">Spending</th>
            <th scope="col" className="r">Orders</th>
            <th scope="col" className="r">Per order</th>
            <th scope="col" className="r">Share</th>
            {admin ? (
              <>
                <th scope="col">Status</th>
                <th scope="col">Location</th>
                <th scope="col">First order</th>
                <th scope="col">Last order</th>
                <th scope="col" className="r">Lifetime orders</th>
                <th scope="col" className="r">Lifetime spending</th>
              </>
            ) : null}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.key}>
              <td>{r.rank}</td>
              <th scope="row">{r.label}</th>
              {admin ? <td>{r.name || <span className="muted">Not sent</span>}</td> : null}
              {showOrg ? <td>{r.orgName}</td> : null}
              <td className="r">{money(r.net)}</td>
              <td className="r">{countFmt(r.orders)}</td>
              <td className="r">{money(r.avgOrder)}</td>
              <td className="r">{r.share == null ? "N/A" : pctValue(r.share * 100, 1)}</td>
              {admin ? (
                <>
                  <td>
                    <Badge tone={r.status === "Active" ? "success" : "neutral"}>{r.status || "Unknown"}</Badge>
                  </td>
                  <td>{r.location || <span className="muted">Not sent</span>}</td>
                  <td>{r.firstOrder || "Unknown"}</td>
                  <td>{r.lastOrder || "Unknown"}</td>
                  <td className="r">{countFmt(r.lifetimeOrders)}</td>
                  <td className="r">{money(r.lifetimeNet)}</td>
                </>
              ) : null}
            </tr>
          ))}
        </tbody>
      </table>
      {unnamed && !admin ? <p className="muted small mt-3">"Customer" and a rank means the store sent no name for that customer.</p> : null}
    </div>
  );
}

export default function TopCustomersPanel({ source, from, to, orgFilter, organizations }) {
  const { role } = useAuth();
  const [state, setState] = useState({ status: "loading", data: null, perOrg: [], error: null });
  const orgCodes = useMemo(() => (organizations || []).map((o) => o.org_code), [organizations]);

  // One read for all organizations (or the one picked above), and, when all are shown, one read per organization so
  // each has its own top 10. Not re-read on live refresh: every Super Admin read is recorded in the activity log.
  useEffect(() => {
    let cancelled = false;
    async function load() {
      setState((s) => (s.data ? s : { status: "loading", data: null, perOrg: [], error: null }));
      const scopes = orgFilter === "ALL" ? orgCodes : [];
      if (source === "demo") {
        setState({
          status: "ready",
          data: demoTopCustomers({ role, from, to, orgCode: orgFilter, limit: LIMIT }),
          perOrg: scopes.map((code) => ({ code, data: demoTopCustomers({ role, from, to, orgCode: code, limit: LIMIT }) })),
          error: null,
        });
        return;
      }
      try {
        const call = (codes) => apiRpc("top_customers_v1", { p_from: from, p_to: to, p_org_codes: codes, p_limit: LIMIT });
        const [data, ...each] = await Promise.all([call(orgFilter === "ALL" ? null : [orgFilter]), ...scopes.map((c) => call([c]))]);
        if (!cancelled) setState({ status: "ready", data, perOrg: scopes.map((code, i) => ({ code, data: each[i] })), error: null });
      } catch (err) {
        if (!cancelled) setState({ status: "error", data: null, perOrg: [], error: explainApiError(err, "Top Customers") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, role, from, to, orgFilter, orgCodes]);

  const d = state.data;
  const admin = d?.role === "super_admin";
  const notes = coverageNotes(d);
  const money = (v) => displayMoney(v);
  const orgName = (code) => (organizations || []).find((o) => o.org_code === code)?.org_name || code;
  const orgIndex = (code) => Math.max(0, (organizations || []).findIndex((o) => o.org_code === code));

  if (state.status === "loading") return <p className="muted">Loading top customers…</p>;
  if (state.status === "error") {
    return (
      <section className="card">
        <p className="error">{state.error?.text || "Could not load top customers."}</p>
      </section>
    );
  }
  if (!d) return null;
  const s = d.summary || {};

  return (
    <>
      <div className="kpi-grid">
        <Kpi label="Identified customers" value={countFmt(s.customers || 0)} note="Bought at least once in the period" icon={Users} />
        <Kpi
          label="Repeat customers"
          value={s.repeat_rate_pct == null ? "N/A" : pctValue(s.repeat_rate_pct, 1)}
          note={`${countFmt(s.repeat_customers || 0)} customers with 2 or more orders`}
          icon={Repeat}
          tone="teal"
        />
        <Kpi
          label="Top 10 share"
          value={s.top_share_pct == null ? "N/A" : pctValue(s.top_share_pct, 1)}
          note={`${money(s.top_net_sales_php)} of ${money(s.identified_net_sales_php)} identified spending`}
          icon={Trophy}
          tone="purple"
        />
        <Kpi
          label="Spending per customer"
          value={s.avg_spend_per_customer_php == null ? "N/A" : money(s.avg_spend_per_customer_php)}
          note="Net sales after returns ÷ identified customers"
          icon={ShieldCheck}
          tone="amber"
        />
      </div>

      <section className="card">
        <CardHead
          title={orgFilter === "ALL" ? "Top 10 customers, all organizations" : `Top 10 customers, ${orgName(orgFilter)}`}
          subtitle="Highest spending in the period: net sales after returns. Share is of identified customers' spending."
        />
        <CustomerTable result={d} label="Top 10 customers" showOrg={orgFilter === "ALL"} />
        {notes.length ? <p className="muted small mt-3">{notes.join(" ")}</p> : null}
        {admin ? <p className="muted small mt-3">{RESTRICTED_NOTE}</p> : null}
      </section>

      {state.perOrg.map(({ code, data }) => {
        const o = (d.organizations || []).find((x) => x.org_code === code);
        return (
          <section className="card" key={code}>
            <CardHead
              title={`Top 10 customers, ${orgName(code)}`}
              subtitle={
                o && o.sends_customer_key
                  ? `${countFmt(o.customers || 0)} identified customers · ${o.identified_share_pct == null ? "N/A" : pctValue(o.identified_share_pct, 1)} of its ${money(o.net_sales_php)} net sales`
                  : "This organization sends no customer key yet"
              }
            />
            {o && !o.sends_customer_key ? (
              <p className="muted small">Its sales count as walk-in or unknown, so it has no customers to rank.</p>
            ) : o && Number(o.customers || 0) > 0 && Number(o.customers) < (d.min_group || 5) ? (
              <p className="muted small">Fewer than {d.min_group || 5} identified customers bought in this period, so they are counted but not listed.</p>
            ) : (
              <CustomerTable result={data} label={`Top 10 customers, ${orgName(code)}`} showOrg={false} />
            )}
          </section>
        );
      })}

      <div className="grid-2">
        <section className="card">
          <CardHead title="Customers by spending" subtitle="Identified customers in the period; groups of fewer than 5 are not counted out" />
          <MetricList
            rows={(d.spend_bands || []).map((b) => [
              b.band,
              b.customers == null && !b.suppressed ? "0" : `${groupCount(b.customers, b.suppressed)}${b.net_sales_php != null ? ` · ${money(b.net_sales_php)}` : ""}`,
            ])}
          />
        </section>
        <section className="card">
          <CardHead title="Customer base" subtitle={d.activity?.rule || "Status is read from orders"} />
          <MetricList
            rows={[
              ["Active customers", groupCount(d.activity?.active, d.activity?.active == null)],
              ["Inactive customers", groupCount(d.activity?.inactive, d.activity?.inactive == null)],
              ...(d.first_order_years || []).map((y) => [`First bought in ${y.first_order_year}`, groupCount(y.customers, y.suppressed)]),
              ...((d.places || []).length
                ? d.places.slice(0, 6).map((p) => [`${p.city}, ${p.province}`, countFmt(p.customers)])
                : [["City and province", "Not sent by the stores yet"]]),
            ]}
          />
        </section>
      </div>

      {orgFilter === "ALL" ? (
        <section className="card">
          <CardHead title="Where customers' spending comes from" subtitle="Share of each organization's net sales from identified customers" />
          <Breakdown
            rows={(d.organizations || []).map((o) => ({
              key: o.org_code,
              label: o.org_name,
              value: Number(o.identified_net_sales_php || 0),
              display: o.sends_customer_key ? money(o.identified_net_sales_php) : "No customer key",
              tone: seriesClass(orgIndex(o.org_code)),
              detail: o.sends_customer_key
                ? `${countFmt(o.customers || 0)} customers · ${o.identified_share_pct == null ? "N/A" : pctValue(o.identified_share_pct, 1)} of ${money(o.net_sales_php)} net sales`
                : `All ${money(o.net_sales_php)} net sales are walk-in or unknown`,
            }))}
            empty="No organizations in this view."
          />
        </section>
      ) : null}
    </>
  );
}
