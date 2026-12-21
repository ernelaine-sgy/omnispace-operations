"use client";

import Link from "next/link";
import { useEffect, useMemo, useState, useRef } from "react";
import { useLiveTick } from "../lib/live";
import { useAuth } from "../lib/auth";
import { Banknote, Building2, ChartLine, ShoppingBag, Table2, Undo2, Wallet } from "lucide-react";
import { Breakdown, CardHead, Kpi, PageTitle, PeriodPicker, PeriodStrip, StockStatus, TargetBars, seriesClass } from "./ui";
import { StoreMultiples } from "./ExecCharts";
import ProfitBridgePanel from "./ProfitBridgePanel";
import StoreSevenTabs, { STORE_TABS } from "./StoreSevenTabs";
import { daysBetween, monthStartBack, recognizedRows, targetsAfterReturns } from "../lib/decision.js";
import { dailySeriesByOrg, shortDay } from "../lib/executive.js";
import { targetStatus } from "../lib/kpiMath.js";
import {
  DataSourceBar,
  DemoBanner,
  MissingSourceNotice,
  StatusBadge,
} from "./DataSourceBar";
import {
  DATE_RANGES,
  apiSelect,
  apiSelectAll,
  dateBounds,
  explainApiError,
  manilaToday,
  summarizeDailyKpis,
} from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { countFmt, dateTimeLabel, dayLabel, displayMoney, monthLabel, pctValue } from "../lib/format";

export default function OrganizationsScreen({ initialOrg = "" }) {
  const { role } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const currency = "PHP";
  const [rangeKey, setRangeKey] = useState("30d");
  const [customRange, setCustomRange] = useState(() => ({ from: "2021-12-01", to: today }));
  const [selectedOrg, setSelectedOrg] = useState(initialOrg || "PSG");
  const [storeTab, setStoreTab] = useState("overview");
  const [state, setState] = useState({ status: "loading", data: null, error: null });

  const bounds = useMemo(() => dateBounds(rangeKey, today, customRange.from, customRange.to), [rangeKey, today, customRange]);

  // Re-read when a store pushes a change (lib/live.js); such a re-read keeps the page as it is until new data arrives.
  const liveTick = useLiveTick({ enabled: source !== "demo" });
  const lastLiveTick = useRef(liveTick);
  useEffect(() => {
    const quiet = lastLiveTick.current !== liveTick;
    lastLiveTick.current = liveTick;
    let cancelled = false;
    async function load() {
      if (!quiet) setState({ status: "loading", data: null, error: null });
      if (source === "demo") {
        const demo = createDemoStore(today);
        if (!cancelled) setState({ status: "ready", data: demo, error: null });
        return;
      }
      try {
        // The target bars show the last three months; their actuals are counted after returns from these days.
        const [organizations, connections, sourceSystems, checkpoints, dailyKpis, targetsVsActual, channelMonthly, inventory, targetDays] =
          await Promise.all([
            apiSelect("v_organizations", { order: "org_key", ascending: true }),
            apiSelect("v_org_connections", { order: "org_key", ascending: true }),
            apiSelect("v_source_systems", { order: "source_system_key", ascending: true }),
            apiSelect("v_sync_checkpoints", { order: "last_success_at", ascending: false }),
            apiSelectAll("v_daily_kpis", {
              order: "full_date",
              ascending: true,
              filters: [
                { op: "gte", col: "full_date", val: bounds.from },
                { op: "lte", col: "full_date", val: bounds.to },
              ],
            }),
            apiSelect("v_target_vs_actual", { order: "target_month_key", ascending: false, limit: 120 }),
            apiSelect("v_channel_share_monthly", { order: "year_month", ascending: false, limit: 120 }),
            apiSelectAll("v_inventory_current", { order: "product_name", ascending: true }),
            apiSelectAll("v_daily_kpis", {
              order: "full_date",
              ascending: true,
              filters: [
                { op: "gte", col: "full_date", val: monthStartBack(today, 2) },
                { op: "lte", col: "full_date", val: today },
              ],
            }),
          ]);
        if (!cancelled) {
          setState({
            status: "ready",
            data: {
              organizations,
              connections,
              sourceSystems,
              checkpoints,
              dailyKpis: recognizedRows(dailyKpis).rows,
              recognized: recognizedRows(dailyKpis).recognized,
              targetsVsActual: targetsAfterReturns(targetsVsActual, targetDays, today),
              channelMonthly,
              inventory,
            },
            error: null,
          });
        }
      } catch (err) {
        if (!cancelled && !quiet) setState({ status: "error", data: null, error: explainApiError(err, "Organizations") });
      }
    }
    load();
    return () => {
      cancelled = true;
    };
  }, [source, today, bounds.from, bounds.to, liveTick]);

  const d = state.data;
  const orgs = d?.organizations || [];
  const activeOrg = useMemo(
    () => orgs.find((o) => o.org_code === selectedOrg) || orgs[0] || null,
    [orgs, selectedOrg]
  );

  // Every organization in the organization order, so the one shown keeps the colour it has on the other screens.
  const orgNamesInOrder = useMemo(() => Object.fromEntries(orgs.map((o) => [o.org_code, o.org_name || o.org_code])), [orgs]);

  const orgDetails = useMemo(() => {
    if (!d || !activeOrg) return null;
    const code = activeOrg.org_code;
    const conn = (d.connections || []).find((c) => c.org_code === code) || null;
    const sys = (d.sourceSystems || []).find((s) => s.org_code === code) || null;
    const cps = (d.checkpoints || []).filter((c) => c.org_code === code);
    const kpis = (d.dailyKpis || []).filter(
      (r) => r.org_code === code && r.full_date >= bounds.from && r.full_date <= bounds.to
    );
    const summary = summarizeDailyKpis(kpis);
    // The store's own sales days in the period: no-sale days inside them are 0, days after its newest one are "no data".
    const salesDays = kpis.filter((r) => Number(r.orders || 0) > 0).map((r) => r.full_date).sort();
    const coverage = { [code]: { first: salesDays[0] || null, last: salesDays[salesDays.length - 1] || null } };
    const byOrg = dailySeriesByOrg(kpis, bounds.from, bounds.to, [code], coverage);
    const lastSalesDay = salesDays[salesDays.length - 1] || null;
    // Net sales targets, the three most recent months, newest first.
    const targets = (d.targetsVsActual || [])
      .filter((t) => t.org_code === code && t.metric === "net_sales")
      .sort((x, y) => String(y.year_month).localeCompare(String(x.year_month)))
      .slice(0, 3);
    const channels = (d.channelMonthly || []).filter((c) => c.org_code === code);
    const latestChanMonth = channels.length ? [...new Set(channels.map((c) => c.year_month))].sort().pop() : null;
    const latestChannels = latestChanMonth ? channels.filter((c) => c.year_month === latestChanMonth) : [];
    const inv = (d.inventory || []).filter((i) => i.org_code === code);
    const stock = {
      in: inv.filter((i) => i.stock_status === "In stock").length,
      low: inv.filter((i) => i.stock_status === "Low stock").length,
      out: inv.filter((i) => i.stock_status === "Out of stock").length,
    };
    const exceptions = inv
      .filter((i) => i.stock_status !== "In stock")
      .sort((x, y) => (x.stock_status === y.stock_status ? Number(y.units_sold_30d || 0) - Number(x.units_sold_30d || 0) : x.stock_status === "Out of stock" ? -1 : 1));
    return { conn, sys, cps, summary, byOrg, lastSalesDay, targets, latestChanMonth, latestChannels, inv, stock, exceptions };
  }, [d, activeOrg, bounds]);

  const [showAllStock, setShowAllStock] = useState(false);
  const money = (v) => displayMoney(v, { currency });

  return (
    <>
      <PageTitle
        title="Organizations"
        subtitle="One organization in depth: its connection, sales, targets, channels and stock."
        actions={
          <Link href="/olap-explorer" className="btn btn-secondary">
            <Table2 size={16} aria-hidden="true" /> Open OLAP Explorer
          </Link>
        }
      />
      <PeriodStrip
        title={`${dayLabel(bounds.from)} – ${dayLabel(bounds.to)}`}
        note="Asia/Manila · complete days, today excluded"
        status={<DataSourceBar source={source} setSource={setSource} note="" />}
      >
        <PeriodPicker
          ranges={DATE_RANGES}
          value={rangeKey}
          onChange={setRangeKey}
          customFrom={customRange.from}
          customTo={customRange.to}
          onCustomChange={(from, to) => setCustomRange({ from, to })}
        />
      </PeriodStrip>
      {source === "demo" ? <DemoBanner /> : null}

      {state.status === "loading" ? <p className="muted">Loading organizations…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load organizations."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" && d ? (
        <>
          <div className="scope-group mb-4" role="group" aria-label="Choose an organization">
            <span className="scope-label" aria-hidden="true">
              <Building2 size={17} /> Organization
            </span>
            {orgs.map((o) => {
              const isSelected = activeOrg?.org_code === o.org_code;
              return (
                <button
                  key={o.org_code}
                  type="button"
                  className={`scope-button ${isSelected ? "is-selected" : ""}`}
                  aria-pressed={isSelected}
                  onClick={() => setSelectedOrg(o.org_code)}
                >
                  {o.org_name}
                </button>
              );
            })}
          </div>
          {activeOrg ? (
            <p className="store-meta">
              {isAdmin ? <StatusBadge value={activeOrg.registry_status} /> : null}
              <span>
                {activeOrg.org_code} · {activeOrg.industry || "Industry not set"} · {activeOrg.hq_city || "City not set"}
              </span>
              {isAdmin ? (
                <span>
                  {activeOrg.registry_status === "pending"
                    ? "Waiting for approval, so it does not sync yet"
                    : orgDetails?.conn?.last_success_at
                      ? `Last good sync ${dateTimeLabel(orgDetails.conn.last_success_at)}`
                      : "No successful sync yet"}
                </span>
              ) : null}
            </p>
          ) : null}

          {activeOrg && orgDetails ? (
            activeOrg.registry_status === "pending" ? (
              <section className="card">
                <CardHead title={activeOrg.org_name} subtitle={`${activeOrg.org_code} · waiting for approval`} action={<StatusBadge value={activeOrg.registry_status} />} />
                <p className="small">
                  This organization stays switched off until its organization code and data mappings are approved. Nothing is
                  connected or synced until then.
                </p>
              </section>
            ) : (
              <>
                <div className="olap-tabs mb-4" role="tablist" aria-label="Organization intelligence tabs">
                  {STORE_TABS.map((t) => (
                    <button
                      key={t.key}
                      type="button"
                      role="tab"
                      aria-selected={storeTab === t.key}
                      className={storeTab === t.key ? "on" : ""}
                      onClick={() => setStoreTab(t.key)}
                    >
                      {t.label}
                    </button>
                  ))}
                </div>

                {storeTab !== "overview" ? (
                  <StoreSevenTabs
                    activeTab={storeTab}
                    orgCode={activeOrg.org_code}
                    orgName={activeOrg.org_name}
                    source={source}
                    bounds={bounds}
                    orgDetails={orgDetails}
                    today={today}
                    isAdmin={isAdmin}
                  />
                ) : (
                  <>
                <div className="kpi-grid">
                  <Kpi
                    label="Total sales"
                    value={money(orgDetails.summary.gross_php)}
                    note="Every completed sale at its price, before discounts and returns"
                    icon={ShoppingBag}
                  />
                  <Kpi
                    label="Revenue"
                    value={money(orgDetails.summary.revenue_php)}
                    note={`Net sales plus ${money(orgDetails.summary.shipping_php)} shipping fees charged`}
                    icon={Banknote}
                    tone="teal"
                  />
                  <Kpi
                    label="Net sales"
                    value={money(orgDetails.summary.net_sales_php)}
                    note={`${countFmt(orgDetails.summary.orders)} orders · ${countFmt(orgDetails.summary.units)} units${d?.recognized ? " · after returns" : ""}`}
                    icon={ChartLine}
                  />
                  <Kpi
                    label="Gross profit"
                    value={orgDetails.summary.gross_profit_php != null && orgDetails.summary.cost_coverage_pct ? money(orgDetails.summary.gross_profit_php) : "N/A"}
                    note={
                      orgDetails.summary.gross_margin_pct != null
                        ? `${pctValue(orgDetails.summary.gross_margin_pct, 1)} margin · ${pctValue(orgDetails.summary.cost_coverage_pct, 0)} of sales have a cost`
                        : "No product costs sent yet"
                    }
                    icon={ChartLine}
                    tone="teal"
                  />
                  <Kpi
                    label="Refunds"
                    value={money(orgDetails.summary.refund_php)}
                    note={`${countFmt(orgDetails.summary.returned_units)} units returned · ${d?.recognized ? "already taken off net sales" : "not taken off net sales"}`}
                    icon={Undo2}
                    tone="amber"
                  />
                  <Kpi
                    label="Operating expenses"
                    value={money(orgDetails.summary.expenses_php)}
                    note={
                      orgDetails.summary.operating_profit_php != null && orgDetails.summary.cost_coverage_pct
                        ? `Operating profit ${money(orgDetails.summary.operating_profit_php)}`
                        : "Operating profit needs product costs"
                    }
                    icon={Wallet}
                    tone="purple"
                  />
                </div>

                <section className="card">
                  <CardHead
                    title="Daily net sales"
                    subtitle={`${activeOrg.org_name} · PHP · days without a sale count as zero${orgDetails.lastSalesDay ? `; no data after ${shortDay(orgDetails.lastSalesDay)}` : ""}`}
                  />
                  <StoreMultiples byOrg={orgDetails.byOrg} names={orgNamesInOrder} wide />
                </section>

                {/* Why this store's gross profit changed: the period ends at the store's own newest sales day, so a store
                    that stopped sending data is compared on the days it has. */}
                {source === "warehouse" && orgDetails.lastSalesDay ? (
                  (() => {
                    const to = orgDetails.lastSalesDay < bounds.to ? orgDetails.lastSalesDay : bounds.to;
                    const span = daysBetween(bounds.from, bounds.to);
                    const from = new Date(Date.parse(`${to}T00:00:00Z`) - span * 86400000).toISOString().slice(0, 10);
                    return <ProfitBridgePanel from={from} to={to} orgCodes={[activeOrg.org_code]} title={`Why ${activeOrg.org_name}'s gross profit changed`} />;
                  })()
                ) : null}

                <div className="grid-2">
                  <section className="card">
                    <CardHead title="Monthly targets" subtitle="Net sales against target, last three months; the line marks 100%" />
                    <TargetBars
                      rows={orgDetails.targets.map((t) => ({
                        key: `${t.year_month}-${t.metric}`,
                        label: `${monthLabel(t.year_month)}${t.metric !== "net_sales" ? ` · ${t.metric.replace(/_/g, " ")}` : ""}`,
                        t,
                        status: targetStatus(t, today, orgDetails.lastSalesDay),
                        money,
                      }))}
                      empty={`No monthly targets are set for ${activeOrg.org_code}.`}
                    />
                  </section>

                  <section className="card">
                    <CardHead
                      title="Sales channels"
                      subtitle={orgDetails.latestChanMonth ? `Share of sales before returns, ${monthLabel(orgDetails.latestChanMonth)}` : "Share of sales before returns"}
                    />
                    <Breakdown
                      scaleMax={100}
                      rows={orgDetails.latestChannels
                        .slice()
                        .sort((x, y) => Number(y.net_sales_php) - Number(x.net_sales_php))
                        .map((c, i) => ({
                          key: c.channel_type,
                          label: c.channel_type,
                          value: Number(c.net_sales_share_pct || 0),
                          display: money(c.net_sales_php),
                          detail: `${countFmt(c.orders)} orders · ${pctValue(c.net_sales_share_pct, 1)} of sales before returns`,
                          tone: seriesClass(i),
                        }))}
                      empty="No channel data for this organization."
                    />
                  </section>
                </div>

                <div className="grid-2">
                  <section className="card">
                    <CardHead title="Current stock status" subtitle="Latest stock snapshot sent by the organization, independent of the period" />
                    <StockStatus counts={orgDetails.stock} />
                  </section>
                  <section className="card">
                    <CardHead
                      title={showAllStock ? "All products" : "Stock to act on"}
                      subtitle={showAllStock ? `${countFmt(orgDetails.inv.length)} products` : "Out of stock first, then low stock; best sellers first"}
                      action={
                        orgDetails.inv.length ? (
                          <button type="button" className="btn btn-secondary" onClick={() => setShowAllStock(!showAllStock)}>
                            {showAllStock ? "Show only low and out of stock" : "Show all products"}
                          </button>
                        ) : null
                      }
                    />
                    {(showAllStock ? orgDetails.inv : orgDetails.exceptions).length ? (
                      <div className="table-wrap" role="region" aria-label="Stock" tabIndex={0}>
                        <table>
                          <thead>
                            <tr>
                              <th>Product</th>
                              <th>Status</th>
                              <th className="r">On hand</th>
                              <th className="r">Reorder at</th>
                              <th className="r">Sold, 30 days</th>
                              <th className="r">Days of stock</th>
                            </tr>
                          </thead>
                          <tbody>
                            {(showAllStock ? orgDetails.inv : orgDetails.exceptions).slice(0, showAllStock ? 1000 : 50).map((item) => (
                              <tr key={item.source_product_id}>
                                <td>
                                  {item.product_name}
                                  <small>{item.sku || item.source_product_id}</small>
                                </td>
                                <td>
                                  <StatusBadge value={item.stock_status} />
                                </td>
                                <td className="r">{countFmt(item.quantity_on_hand)}</td>
                                <td className="r">{item.reorder_level_missing ? "Not set" : countFmt(item.reorder_level)}</td>
                                <td className="r">{countFmt(item.units_sold_30d)}</td>
                                <td className="r">{item.days_of_inventory != null ? `${item.days_of_inventory}` : "–"}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    ) : (
                      <p className="muted small">{orgDetails.inv.length ? "Nothing is low or out of stock." : `No stock snapshot from ${activeOrg.org_code} yet.`}</p>
                    )}
                    {!showAllStock && orgDetails.exceptions.length > 50 ? (
                      <p className="muted small">Showing 50 of {countFmt(orgDetails.exceptions.length)}. Use “Show all products” for the full list.</p>
                    ) : null}
                  </section>
                </div>
                  </>
                )}
              </>
            )
          ) : null}
        </>
      ) : null}
    </>
  );
}
