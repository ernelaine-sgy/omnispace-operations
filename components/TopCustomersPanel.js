"use client";

// The Customers tab of BI Analytics: Top Customers for the period and organization picked above it. Everything comes
// from api.top_customers_v1, which shapes the answer by role in the database (migration 60): Executives get anonymized
// analytics (ranks, spending, aggregated groups); Super Admins get pseudonymized account monitoring. The browser never
// receives a customer's name, contact, address or the store's own customer code.

import { useEffect, useMemo, useState } from "react";
import { Lock, Repeat, ShieldCheck, Trophy, Users } from "lucide-react";
import { useAuth } from "../lib/auth";
import { apiRpc, explainApiError } from "../lib/platform";
import { countFmt, displayMoney, pctValue } from "../lib/format";
import { PRIVACY_TABLE, RESTRICTED_NOTE, accountCard, coverageNotes, customerRows, demoTopCustomers, groupCount } from "../lib/topCustomers.js";
import { Breakdown, Badge, CardHead, Kpi, MetricList, seriesClass } from "./ui";

export default function TopCustomersPanel({ source, from, to, orgFilter, organizations, liveTick }) {
  const { role } = useAuth();
  const [state, setState] = useState({ status: "loading", data: null, error: null });
  const [openId, setOpenId] = useState(null);

  useEffect(() => {
    let cancelled = false;
    async function load() {
      setState((s) => (s.data ? s : { status: "loading", data: null, error: null }));
      if (source === "demo") {
        setState({ status: "ready", data: demoTopCustomers({ role, from, to, orgCode: orgFilter }), error: null });
        return;
      }
      try {
        const data = await apiRpc("top_customers_v1", {
          p_from: from,
          p_to: to,
          p_org_codes: orgFilter === "ALL" ? null : [orgFilter],
          p_limit: 10,
        });
        if (!cancelled) setState({ status: "ready", data, error: null });
      } catch (err) {
        if (!cancelled) setState({ status: "error", data: null, error: explainApiError(err, "Top Customers") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, role, from, to, orgFilter, liveTick]);

  const d = state.data;
  const rows = useMemo(() => customerRows(d), [d]);
  const admin = d?.role === "super_admin";
  const notes = coverageNotes(d);
  const money = (v) => displayMoney(v);
  const orgIndex = (code) => Math.max(0, (organizations || []).findIndex((o) => o.org_code === code));
  const open = rows.find((r) => r.key === openId) || null;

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

      {notes.length ? (
        <section className="card notice" role="status">
          <Users size={20} strokeWidth={1.8} aria-hidden="true" />
          <div className="muted small">
            {notes.map((n) => (
              <p key={n}>{n}</p>
            ))}
          </div>
        </section>
      ) : null}

      <div className="grid-2">
        <section className="card">
          <CardHead
            title="Top customers"
            subtitle={
              admin
                ? "Highest spending in the period, net sales after returns. Customers are shown by pseudonym; open one for its account summary."
                : "Highest spending in the period, net sales after returns. Customers are ranked, not named or coded."
            }
          />
          {admin ? (
            rows.length ? (
              <div className="table-wrap" tabIndex={0} role="region" aria-label="Top customers by pseudonym">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">#</th>
                      <th scope="col">Customer ID</th>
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
                        <th scope="row">
                          <button type="button" className="table-link" onClick={() => setOpenId(r.key === openId ? null : r.key)} aria-expanded={r.key === openId}>
                            {r.label}
                          </button>
                        </th>
                        <td>{r.orgName}</td>
                        <td className="r">{money(r.net)}</td>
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
              <p className="muted small">No identified customers to list for this period.</p>
            )
          ) : (
            <Breakdown
              rows={rows.map((r) => ({
                key: r.key,
                label: `${r.label} · ${r.orgName}`,
                value: r.net,
                display: money(r.net),
                tone: seriesClass(orgIndex(r.orgCode)),
                detail: `${countFmt(r.orders)} ${r.orders === 1 ? "order" : "orders"} · ${money(r.avgOrder)} per order`,
                share: r.share,
                shareOf: "identified spending",
              }))}
              empty="No identified customers to list for this period."
            />
          )}
        </section>

        {admin && open ? (
          <section className="card" aria-live="polite">
            <CardHead
              title="Customer account details"
              subtitle={`${open.orgName} · pseudonymized record`}
              action={<Badge tone={open.status === "Active" ? "success" : "neutral"}>{open.status || "Unknown"}</Badge>}
            />
            <MetricList rows={accountCard(open, money)} />
            <div className="notice mt-3">
              <Lock size={18} strokeWidth={1.8} aria-hidden="true" />
              <div>
                <h2>Restricted personal information</h2>
                <p className="muted small">{RESTRICTED_NOTE}</p>
              </div>
            </div>
          </section>
        ) : (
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
        )}
      </div>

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

      <details className="card">
        <summary>
          <strong>What you can see about customers</strong> <span className="muted small">({admin ? "Super Admin" : "Executive"})</span>
        </summary>
        <MetricList rows={PRIVACY_TABLE.map((p) => [p.field, admin ? p.super_admin : p.executive])} />
        <p className="muted small mt-3">
          The database applies these rules before anything reaches this page.{admin ? " Each time you open this list it is recorded in the activity log." : ""}
        </p>
      </details>
    </>
  );
}
