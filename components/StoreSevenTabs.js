"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { AlertTriangle, Info, Package, ShieldAlert, TrendingUp, Truck, Users } from "lucide-react";
import { Breakdown, CardHead, Kpi, seriesClass } from "./ui";
import { StatusBadge } from "./DataSourceBar";
import ProfitBridgePanel from "./ProfitBridgePanel";
import EChartBox from "./EChartBox";
import { apiRpc, apiSelect, apiSelectAll, explainApiError } from "../lib/platform";
import { isStockInType as isStockIn, movementsForPeriod, stockInDays, suppliersForPeriod } from "../lib/periodViews.js";
import { bucketKey, bucketLabel, grainNoun, resolveGrain, sameYearOf } from "../lib/periods.js";
import { daysBetween } from "../lib/olap.js";
import { generateDemoLines, runDemoOlap } from "../lib/olapDemo";
import { countFmt, dateTimeLabel, displayMoney, pctValue } from "../lib/format";

export const STORE_TABS = [
  { key: "overview", label: "Overview" },
  { key: "sales", label: "Sales" },
  { key: "profitability", label: "Profitability" },
  { key: "inventory", label: "Inventory" },
  // The tab shows sales channels, payment methods and regions, not customers (ZPU and KpopHAVEN send one anonymous
  // customer each), so it is named for what it shows (system review M-03). The key stays for old links.
  { key: "customers", label: "Channels & payments" },
  { key: "suppliers", label: "Suppliers" },
  { key: "forecasts", label: "Forecasts & Risks" },
];

// A view whose data the organization does not send yet. Super Admins see which fields are missing and why;
// executives see one plain line, without contract versions or field lists (QA review, Dec 2026).
function MissingContractCard({ title, missingFields, reason, isAdmin }) {
  if (!isAdmin) {
    return (
      <section className="card">
        <CardHead title={title} />
        <p className="muted small">This organization does not send this data yet.</p>
      </section>
    );
  }
  return (
    <section className="card" style={{ borderLeft: "4px solid var(--warning, #d97706)" }}>
      <CardHead title={title} subtitle="Awaiting Contract v1.4 data from organization" />
      <p className="small">
        <Info size={15} aria-hidden="true" style={{ verticalAlign: "text-bottom", marginRight: "6px" }} />
        {reason}
      </p>
      <div className="olap-row mt-2" style={{ flexWrap: "wrap", gap: "6px" }}>
        {missingFields.map((f) => (
          <span key={f} className="badge badge-warning">
            {f}
          </span>
        ))}
      </div>
    </section>
  );
}

const STORE_CONFIG = {
  ZPU: {
    salesTitle: "Demand by Component Category",
    salesSub: "Sales before returns & units across CPUs, GPUs, memory, storage and peripherals",
    profitTitle: "Margin by Product (ZPU)",
    profitSub: "Identify high-volume, low-margin SKUs and cost coverage",
    invTitle: "Slow & Obsolete Stock (ZPU)",
    invSub: "Products with 0 units sold in 30d or >180 days of stock on hand",
    salesMissing: ["Component Generation", "Compatibility Matrix"],
    salesMissingReason: "Component generation and hardware compatibility analytics require Contract v1.4 attributes.",
    invMissing: ["Stock Receipt Dates"],
    invMissingReason: "Exact receipt-date aging buckets require stock receipt dates in Contract v1.4.",
  },
  PSG: {
    salesTitle: "Category & Sport Demand (ProSportsGear)",
    salesSub: "Sales before returns & orders by category",
    profitTitle: "Category Margin & Markdowns (ProSportsGear)",
    profitSub: "Gross margin % vs discount erosion per category",
    invTitle: "Inventory & Sell-Through Exceptions (ProSportsGear)",
    invSub: "Out-of-stock, low-stock, and high-cover items",
    salesMissing: ["Sport Tag", "Season", "Promotion ID", "Promo Baseline"],
    salesMissingReason: "Weekly sales heatmaps by season and promotion lift require season and promotion identifiers in Contract v1.4.",
    invMissing: ["Size", "Color", "Opening Units", "Stock Receipts"],
    invMissingReason: "Size/color availability matrices and exact sell-through % require variant attributes and receipts in Contract v1.4.",
  },
  KPOP: {
    salesTitle: "Album & Merchandise Sales (KpopHAVEN)",
    salesSub: "Sales before returns & units by category and channel",
    profitTitle: "Margin by Product & Category (KpopHAVEN)",
    profitSub: "Gross margin % and costed sales coverage",
    invTitle: "Available Stock & Allocation Risk (KpopHAVEN)",
    invSub: "Out-of-stock and low-cover releases/merchandise",
    salesMissing: ["Artist / Group", "Album Version", "Release Date"],
    salesMissingReason: "Release-aligned sales curves and margin by artist/album version require artist and release date fields in Contract v1.4.",
    invMissing: ["Pre-order Commitments", "Inbound Shipments", "Cancellations"],
    invMissingReason: "Pre-order allocation vs available/inbound stock requires pre-order commitment feeds in Contract v1.4.",
  },
};

export default function StoreSevenTabs({ activeTab, orgCode, orgName, source, bounds, orgDetails, today, isAdmin = false }) {
  const [olapState, setOlapState] = useState({ status: "idle", data: null, error: null });
  const [v14State, setV14State] = useState({ variants: [], fallbackCatalog: [] });
  // Suppliers and Inventory tabs: deliveries and stock movements for the days of the period (migration 56), and the
  // all-time summaries (migration 54) that say whether the organization sends them at all. daily: false = the daily
  // views are not in the database yet, so the all-time summaries are shown and labelled as such.
  const [stockState, setStockState] = useState({ status: "idle", daily: false, receiptDays: [], moveDays: [], receiptsAll: [], movesAll: [] });
  const [riskState, setRiskState] = useState({ status: "idle", insights: [], dqIssues: [], risks: [], forecastRun: null, forecastPoints: [], reorders: [] });
  const [reviewBusy, setReviewBusy] = useState(false);
  const [forecastBusy, setForecastBusy] = useState(false);
  const [forecastReload, setForecastReload] = useState(0);
  const cfg = STORE_CONFIG[orgCode] || STORE_CONFIG.PSG;
  const money = (v) => displayMoney(v, "PHP");
  const periodText = bounds.from === bounds.to ? shortDayText(bounds.from) : `${shortDayText(bounds.from)} – ${shortDayText(bounds.to)}`;

  useEffect(() => {
    if (activeTab === "overview") return;
    let cancelled = false;

    async function loadTab() {
      if (activeTab === "suppliers" || activeTab === "inventory") {
        if (source === "demo") return;
        setStockState((st) => ({ ...st, status: "loading" }));
        const org = { op: "eq", col: "org_code", val: orgCode };
        const span = (col) => [org, { op: "gte", col, val: bounds.from }, { op: "lte", col, val: bounds.to }];
        const [receiptDays, moveDays, receiptsAll, movesAll] = await Promise.all([
          apiSelectAll("v_v14_receipts_daily", { filters: span("receipt_date"), order: "receipt_date", ascending: true }).catch(() => null),
          apiSelectAll("v_v14_movements_daily", { filters: span("movement_date"), order: "movement_date", ascending: true }).catch(() => null),
          apiSelect("v_v14_supplier_receipts", { filters: [org], limit: 200 }).catch(() => []),
          apiSelect("v_v14_inventory_movements", { filters: [org], limit: 50 }).catch(() => []),
        ]);
        if (!cancelled) {
          setStockState({
            status: "ready",
            daily: receiptDays != null && moveDays != null,
            receiptDays: receiptDays || [],
            moveDays: moveDays || [],
            receiptsAll: receiptsAll || [],
            movesAll: movesAll || [],
          });
        }
        return;
      }
      if (source !== "demo" && activeTab === "sales") {
        const viewName = "v_v14_product_variants";
        const rows = await apiSelect(viewName, {
          filters: [{ op: "eq", col: "org_code", val: orgCode }],
          limit: 50,
        }).catch(() => []);
        let fallbackCatalog = [];
        if (activeTab === "sales" && (!rows || rows.length === 0)) {
          fallbackCatalog = await apiSelect("v_inventory_current", {
            filters: [{ op: "eq", col: "org_code", val: orgCode }],
            order: "units_sold_30d",
            ascending: false,
            limit: 50,
          }).catch(() => []);
        }
        if (!cancelled) {
          setV14State((prev) => ({ ...prev, variants: rows || [], fallbackCatalog: fallbackCatalog || [] }));
        }
      }
      if (activeTab === "forecasts") {
        if (source === "demo") {
          setRiskState({ status: "ready", insights: [], dqIssues: [], risks: [], forecastRun: null, forecastPoints: [], reorders: [] });
          return;
        }
        setRiskState((s) => ({ ...s, status: "loading" }));
        try {
          const [insights, dqIssues, risks, fRuns, reorders] = await Promise.all([
            apiSelect("v_insights", { filters: [{ op: "eq", col: "org_code", val: orgCode }], order: "last_detected_at", ascending: false, limit: 30 }).catch(() => []),
            apiSelect("v_dq_issues", { filters: [{ op: "eq", col: "org_code", val: orgCode }], order: "created_at", ascending: false, limit: 30 }).catch(() => []),
            apiSelect("v_risk_register", { order: "score", ascending: false, limit: 30 }).catch(() => []),
            apiSelect("v_forecast_runs", { filters: [{ op: "eq", col: "org_code", val: orgCode }], order: "created_at", ascending: false, limit: 1 }).catch(() => []),
            apiSelect("v_reorder_recommendations", { filters: [{ op: "eq", col: "org_code", val: orgCode }], order: "created_at", ascending: false, limit: 30 }).catch(() => []),
          ]);
          const latestRun = fRuns?.[0] || null;
          const fPoints = latestRun
            ? await apiSelect("v_forecast_points", {
                filters: [{ op: "eq", col: "run_id", val: latestRun.run_id }],
                order: "forecast_date",
                ascending: true,
                limit: 120,
              }).catch(() => [])
            : [];
          if (!cancelled) {
            setRiskState({
              status: "ready",
              insights: insights || [],
              dqIssues: dqIssues || [],
              risks: (risks || []).filter((r) => !r.org_code || r.org_code === orgCode),
              forecastRun: latestRun,
              forecastPoints: fPoints || [],
              reorders: reorders || [],
            });
          }
        } catch {
          if (!cancelled) setRiskState({ status: "ready", insights: [], dqIssues: [], risks: [], forecastRun: null, forecastPoints: [], reorders: [] });
        }
        return;
      }

      if (activeTab === "inventory") return;

      setOlapState({ status: "loading", data: null, error: null });
      const filters = { organization: [orgCode] };
      const req =
        activeTab === "sales"
          ? {
              p_dimensions: ["category"],
              p_measures: ["net_sales", "orders", "units", "discounts"],
              p_mode: "group",
              p_date_from: bounds.from,
              p_date_to: bounds.to,
              p_filters: filters,
              p_limit: 50,
            }
          : activeTab === "profitability"
            ? {
                p_dimensions: [orgCode === "ZPU" ? "product" : "category"],
                p_measures: ["net_sales", "discounts", "cogs", "gross_profit", "gross_margin_pct", "cost_coverage_pct"],
                p_mode: "group",
                p_date_from: bounds.from,
                p_date_to: bounds.to,
                p_filters: filters,
                p_limit: 50,
              }
            : {
                // customers tab: channel + payment + region breakdown
                p_dimensions: ["channel", "payment_method", "region"],
                p_measures: ["net_sales", "orders", "avg_order_value"],
                p_mode: "group",
                p_date_from: bounds.from,
                p_date_to: bounds.to,
                p_filters: filters,
                p_limit: 50,
              };

      try {
        if (source === "demo") {
          const lines = generateDemoLines({ endDate: today, days: 365 });
          const res = runDemoOlap(lines, req);
          if (!cancelled) setOlapState({ status: "ready", data: res.rows || [], error: null });
        } else {
          const res = await apiRpc("olap", req);
          if (!cancelled) setOlapState({ status: "ready", data: res?.rows || [], error: null });
        }
      } catch (err) {
        if (!cancelled) setOlapState({ status: "error", data: null, error: explainApiError(err, "Organization Analytics") });
      }
    }

    loadTab();
    return () => {
      cancelled = true;
    };
  }, [activeTab, orgCode, source, bounds.from, bounds.to, today, forecastReload]);

  if (activeTab === "sales") {
    const rows = (olapState.data || []).slice().sort((a, b) => Number(b.net_sales || 0) - Number(a.net_sales || 0));
    const maxSales = rows.reduce((m, r) => Math.max(m, Number(r.net_sales || 0)), 1);
    return (
      <div className="grid-2" style={{ alignItems: "start" }}>
        <section className="card">
          <CardHead title={cfg.salesTitle} subtitle={`${orgName} · ${cfg.salesSub}`} />
          {olapState.status === "loading" ? <p className="muted">Loading sales breakdown…</p> : null}
          {olapState.status === "error" ? <p className="error">{olapState.error?.text || "Could not load sales."}</p> : null}
          {olapState.status === "ready" ? (
            <Breakdown
              scaleMax={maxSales}
              rows={rows.map((r, i) => ({
                key: r.category,
                label: r.category || "(Uncategorized)",
                value: Number(r.net_sales || 0),
                display: money(r.net_sales),
                detail: `${countFmt(r.orders)} orders · ${countFmt(r.units)} units · Discounts ${money(r.discounts)}`,
                tone: seriesClass(i),
              }))}
              empty={`No completed sales for ${orgCode} in this period.`}
            />
          ) : null}
        </section>
        {v14State.variants.length ? (
          <section className="card">
            <CardHead title="Product variants and attributes" subtitle={`${countFmt(v14State.variants.length)} tracked variants (v1.4)`} />
            <div className="scroll">
              <table>
                {orgCode === "PSG" ? (
                  <>
                    <thead><tr><th>Product</th><th>SKU</th><th>Size</th><th>Color</th><th>Sport / Tags</th></tr></thead>
                    <tbody>
                      {v14State.variants.slice(0, 20).map((v) => (
                        <tr key={v.source_variant_id}>
                          <td><strong>{v.product_name}</strong><div className="muted small">{v.category || "–"}</div></td>
                          <td>{v.sku || "–"}</td>
                          <td>{v.size || "–"}</td>
                          <td>{v.color || "–"}</td>
                          <td>{Array.isArray(v.sport_tag) && v.sport_tag.length ? v.sport_tag.join(", ") : "–"}</td>
                        </tr>
                      ))}
                    </tbody>
                  </>
                ) : (
                  <>
                    <thead>
                      <tr>
                        <th>Product</th>
                        <th>SKU</th>
                        <th>Category</th>
                        <th>{orgCode === "KPOP" ? "Version / Artist" : "Specs / Material"}</th>
                        <th className="r">Price</th>
                      </tr>
                    </thead>
                    <tbody>
                      {v14State.variants.slice(0, 20).map((v) => (
                        <tr key={v.source_variant_id}>
                          <td><strong>{v.product_name}</strong></td>
                          <td>{v.sku || "–"}</td>
                          <td>{v.category || "–"}</td>
                          <td>{v.material || v.size || v.color || (Array.isArray(v.sport_tag) && v.sport_tag.length ? v.sport_tag.join(", ") : "–")}</td>
                          <td className="r">{v.price_php != null ? money(v.price_php) : "–"}</td>
                        </tr>
                      ))}
                    </tbody>
                  </>
                )}
              </table>
            </div>
          </section>
        ) : v14State.fallbackCatalog.length ? (
          <section className="card">
            <CardHead title="Product catalog and stock" subtitle={`${countFmt(v14State.fallbackCatalog.length)} tracked products (v1.3 catalog · awaiting v1.4 variant sync)`} />
            <div className="scroll">
              <table>
                <thead><tr><th>Product</th><th>SKU</th><th className="r">On Hand</th><th className="r">30d Sold</th><th>Status</th></tr></thead>
                <tbody>
                  {v14State.fallbackCatalog.slice(0, 20).map((p) => (
                    <tr key={p.product_key}>
                      <td><strong>{p.product_name}</strong></td>
                      <td>{p.sku || "–"}</td>
                      <td className="r">{countFmt(p.quantity_on_hand)}</td>
                      <td className="r">{countFmt(p.units_sold_30d)}</td>
                      <td>{p.stock_status || "–"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        ) : null}
      </div>
    );
  }

  if (activeTab === "profitability") {
    const rows = (olapState.data || []).slice().sort((a, b) => Number(b.net_sales || 0) - Number(a.net_sales || 0));
    const dimKey = orgCode === "ZPU" ? "product" : "category";
    return (
      <>
        <section className="card">
          <CardHead title={cfg.profitTitle} subtitle={`${orgName} · ${cfg.profitSub} · before returns`} />
          {olapState.status === "loading" ? <p className="muted">Loading profitability…</p> : null}
          {olapState.status === "error" ? <p className="error">{olapState.error?.text || "Could not load profitability."}</p> : null}
          {olapState.status === "ready" ? (
            <div className="scroll">
              <table>
                <thead>
                  <tr>
                    <th>{orgCode === "ZPU" ? "Product" : "Category"}</th>
                    <th className="r">Sales before returns</th>
                    <th className="r">Discounts</th>
                    <th className="r">COGS</th>
                    <th className="r">Gross profit</th>
                    <th className="r">Margin %</th>
                    <th className="r">Cost coverage</th>
                  </tr>
                </thead>
                <tbody>
                  {rows.map((r, idx) => (
                    <tr key={`${r[dimKey]}-${idx}`}>
                      <td><strong>{r[dimKey] || "(Unmapped)"}</strong></td>
                      <td className="r">{money(r.net_sales)}</td>
                      <td className="r">{money(r.discounts)}</td>
                      <td className="r">{r.cogs != null ? money(r.cogs) : "Not tracked"}</td>
                      <td className="r">{r.gross_profit != null ? money(r.gross_profit) : "Not tracked"}</td>
                      <td className="r">{r.gross_margin_pct != null ? pctValue(r.gross_margin_pct, 1) : "–"}</td>
                      <td className="r">{r.cost_coverage_pct != null ? pctValue(r.cost_coverage_pct, 0) : "0%"}</td>
                    </tr>
                  ))}
                  {!rows.length ? <tr><td colSpan={7} className="muted">No profitability rows for this period.</td></tr> : null}
                </tbody>
              </table>
            </div>
          ) : null}
        </section>
        {source === "warehouse" && orgDetails?.lastSalesDay ? (
          <ProfitBridgePanel from={bounds.from} to={orgDetails.lastSalesDay < bounds.to ? orgDetails.lastSalesDay : bounds.to} orgCodes={[orgCode]} title={`Profit Bridge (${orgName})`} />
        ) : null}
      </>
    );
  }

  if (activeTab === "inventory") {
    const inv = orgDetails?.inv || [];
    const slowOrObsolete = inv.filter((it) => Number(it.quantity_on_hand || 0) > 0 && (Number(it.units_sold_30d || 0) === 0 || Number(it.days_of_inventory || 0) > 180));
    const displayRows = orgCode === "ZPU" ? slowOrObsolete : orgDetails?.exceptions || [];
    const inCount = inv.filter((i) => i.stock_status === "In stock").length;
    const lowCount = inv.filter((i) => i.stock_status === "Low stock").length;
    const outCount = inv.filter((i) => i.stock_status === "Out of stock").length;
    return (
      <div className="grid-2" style={{ alignItems: "start" }}>
        <section className="card">
          <CardHead title={cfg.invTitle} subtitle={`${orgName} · ${cfg.invSub}`} />
          <div className="scroll">
            <table>
              <thead>
                <tr>
                  <th>Product</th>
                  <th>Status</th>
                  <th className="r">On hand</th>
                  <th className="r">30d sold</th>
                  <th className="r">Days cover</th>
                </tr>
              </thead>
              <tbody>
                {displayRows.slice(0, 50).map((it) => (
                  <tr key={it.source_product_id}>
                    <td>
                      <div><strong>{it.product_name}</strong></div>
                      <div className="muted small">{it.sku || it.source_product_id}</div>
                    </td>
                    <td><StatusBadge value={it.stock_status} /></td>
                    <td className="r">{countFmt(it.quantity_on_hand)}</td>
                    <td className="r">{countFmt(it.units_sold_30d)}</td>
                    <td className="r">{it.days_of_inventory != null ? it.days_of_inventory : "–"}</td>
                  </tr>
                ))}
                {!displayRows.length ? <tr><td colSpan={5} className="muted">No inventory exceptions found for {orgCode}.</td></tr> : null}
              </tbody>
            </table>
          </div>
        </section>
        <div style={{ display: "grid", gap: "var(--space-grid)" }}>
          {inv.length ? (
            <section className="card">
              <CardHead title="Stock health mix" subtitle={`${countFmt(inv.length)} tracked SKUs`} />
              <EChartBox
                height={220}
                ariaLabel={`${orgName} stock health donut chart`}
                option={{
                  color: ["#2f8f5b", "#c27a14", "#c2453d"],
                  tooltip: { trigger: "item", formatter: "{b}: {c} SKUs ({d}%)" },
                  legend: { top: 0 },
                  series: [
                    {
                      type: "pie",
                      radius: ["45%", "74%"],
                      center: ["50%", "58%"],
                      label: { formatter: "{b}: {c}" },
                      data: [
                        { name: "In stock", value: inCount },
                        { name: "Low stock", value: lowCount },
                        { name: "Out of stock", value: outCount },
                      ].filter((d) => d.value > 0),
                    },
                  ],
                }}
              />
            </section>
          ) : null}
          {stockState.status === "loading" ? <p className="muted small">Loading stock movements…</p> : null}
          {stockState.status === "ready" && stockState.movesAll.length ? (
            <MovementsCard stockState={stockState} periodText={periodText} />
          ) : stockState.status === "ready" ? (
            <MissingContractCard title="Organization-Specific Inventory Views" missingFields={cfg.invMissing} reason={cfg.invMissingReason} isAdmin={isAdmin} />
          ) : null}
        </div>
      </div>
    );
  }

  if (activeTab === "customers") {
    const rows = (olapState.data || []).slice().sort((a, b) => Number(b.net_sales || 0) - Number(a.net_sales || 0));
    const byPayment = rows.reduce((acc, r) => {
      const k = r.payment_method || "Other";
      acc[k] = (acc[k] || 0) + Number(r.net_sales || 0);
      return acc;
    }, {});
    const paymentData = Object.entries(byPayment)
      .map(([name, value]) => ({ name, value: Number(value.toFixed(2)) }))
      .filter((d) => d.value > 0)
      .sort((a, b) => b.value - a.value);
    return (
      <div className="grid-2" style={{ alignItems: "start" }}>
        <section className="card">
          <CardHead title="Channels, payments and regions" subtitle={`${orgName} · Orders and sales before returns by sales channel, payment method and region`} />
          {olapState.status === "loading" ? <p className="muted">Loading channels and payments…</p> : null}
          {olapState.status === "ready" ? (
            <div className="scroll">
              <table>
                <thead>
                  <tr><th>Channel</th><th>Payment</th><th>Region</th><th className="r">Orders</th><th className="r">Sales before returns</th><th className="r">AOV</th></tr>
                </thead>
                <tbody>
                  {rows.slice(0, 30).map((r, idx) => (
                    <tr key={idx}>
                      <td>{r.channel}</td>
                      <td>{r.payment_method}</td>
                      <td>{r.region}</td>
                      <td className="r">{countFmt(r.orders)}</td>
                      <td className="r">{money(r.net_sales)}</td>
                      <td className="r">{money(r.avg_order_value)}</td>
                    </tr>
                  ))}
                  {!rows.length ? <tr><td colSpan={6} className="muted">No orders in this period.</td></tr> : null}
                </tbody>
              </table>
            </div>
          ) : null}
        </section>
        <section className="card">
          <CardHead title="Payment Method Share" subtitle="Sales before returns, by payment method" />
          {paymentData.length ? (
            <EChartBox
              height={260}
              ariaLabel={`${orgName} payment method share donut chart`}
              option={{
                tooltip: {
                  trigger: "item",
                  formatter: (p) => `${p.name}: ${displayMoney(p.value, { exact: true })} (${p.percent}%)`,
                },
                legend: { top: 0, type: "scroll" },
                series: [
                  {
                    type: "pie",
                    radius: ["45%", "74%"],
                    center: ["50%", "58%"],
                    label: { formatter: "{b}: {d}%" },
                    data: paymentData,
                  },
                ],
              }}
            />
          ) : (
            <p className="muted small">No payment data in this period.</p>
          )}
        </section>
      </div>
    );
  }

  if (activeTab === "suppliers") {
    if (source === "demo") {
      return (
        <MissingContractCard
          title={`Suppliers & Inbound Fulfillment (${orgName})`}
          missingFields={["Supplier Directory", "Actual Receipt Date"]}
          reason="Demo data has no supplier deliveries."
          isAdmin={isAdmin}
        />
      );
    }
    if (stockState.status !== "ready") return <p className="muted">Loading suppliers…</p>;
    if (stockState.receiptsAll.length) {
      return <SuppliersCard orgName={orgName} stockState={stockState} periodText={periodText} bounds={bounds} />;
    }
    // No supplier deliveries are sent at all. If the organization's stock movements show stock being added, show that
    // (real data, for the period), and say plainly what is missing.
    if (stockState.movesAll.some((m) => isStockIn(m.movement_type) && Number(m.net_quantity_delta || 0) > 0)) {
      return <StockInCard orgName={orgName} stockState={stockState} periodText={periodText} bounds={bounds} isAdmin={isAdmin} />;
    }
    return (
      <MissingContractCard
        title={`Suppliers & Inbound Fulfillment (${orgName})`}
        missingFields={["Supplier Directory", "Lead Time Days", "Promised Receipt Date", "Actual Receipt Date", "Defect / Return Rate"]}
        reason="Supplier lead times, on-time delivery %, fill rate, and defect/return rates require supplier and inbound receipt entities in Contract v1.4."
        isAdmin={isAdmin}
      />
    );
  }

  // forecasts tab
  async function handleGenerateForecast() {
    setForecastBusy(true);
    try {
      await apiRpc("generate_baseline_forecast", { p_org_code: orgCode, p_horizon_days: 14 });
      setForecastReload((n) => n + 1);
    } catch {
      // ignore
    } finally {
      setForecastBusy(false);
    }
  }

  async function reviewReorder(recId, nextStatus) {
    setReviewBusy(true);
    try {
      await apiRpc("review_reorder_recommendation", { p_rec_id: recId, p_status: nextStatus });
      setRiskState((s) => ({
        ...s,
        reorders: s.reorders.map((r) => (r.rec_id === recId ? { ...r, status: nextStatus } : r)),
      }));
    } catch {
      // ignore
    } finally {
      setReviewBusy(false);
    }
  }

  const fRun = riskState.forecastRun;
  const fPts = riskState.forecastPoints || [];
  const forecastOption = fPts.length
    ? {
        tooltip: { trigger: "axis" },
        legend: { top: 0 },
        grid: { left: 56, right: 16, top: 36, bottom: 28 },
        xAxis: { type: "category", data: fPts.map((p) => p.forecast_date) },
        yAxis: { type: "value" },
        series: [
          { name: "Actual", type: "line", data: fPts.map((p) => (p.is_future ? null : p.actual_value)), smooth: 0.2 },
          { name: "Forecast", type: "line", lineStyle: { type: "dashed" }, data: fPts.map((p) => p.predicted_value), smooth: 0.2 },
          { name: "Upper 80%", type: "line", lineStyle: { opacity: 0.35, width: 1 }, showSymbol: false, data: fPts.map((p) => p.upper_bound) },
          { name: "Lower 80%", type: "line", lineStyle: { opacity: 0.35, width: 1 }, showSymbol: false, data: fPts.map((p) => p.lower_bound) },
        ],
      }
    : null;

  return (
    <div className="grid-2" style={{ alignItems: "start" }}>
      <section className="card">
        <CardHead
          title={`Active Risks & Alerts (${orgName})`}
          subtitle={isAdmin ? "Live Decision Support rules & Phase 2 Data Quality issues" : "Active business alerts for this organization"}
        />
        {riskState.status === "loading" ? <p className="muted">Loading risks and alerts…</p> : null}
        {riskState.status === "ready" ? (
          <>
            <h3 className="small">{isAdmin ? `Decision Insights (${riskState.insights.length})` : `Business Alerts (${riskState.insights.length})`}</h3>
            <ul className="muted small" style={{ paddingLeft: "18px" }}>
              {riskState.insights.slice(0, 8).map((ins) => (
                <li key={ins.insight_id}>
                  <strong>[{ins.severity}]</strong> {ins.title} — {ins.summary}
                </li>
              ))}
              {!riskState.insights.length ? <li>No active alerts for {orgCode}.</li> : null}
            </ul>

            {isAdmin ? (
              <>
                <h3 className="small mt-3">Data Quality Issues ({riskState.dqIssues.length})</h3>
                <ul className="muted small" style={{ paddingLeft: "18px" }}>
                  {riskState.dqIssues.slice(0, 8).map((dq) => (
                    <li key={dq.issue_id}>
                      <strong>[{dq.severity}]</strong> {dq.title} ({dq.status})
                    </li>
                  ))}
                  {!riskState.dqIssues.length ? <li>No open DQ issues logged for {orgCode}.</li> : null}
                </ul>
              </>
            ) : null}
          </>
        ) : null}
      </section>

      <section className="card" style={{ borderLeft: "4px solid var(--indigo, #4f46e5)" }}>
        <CardHead
          title="Demand & Sales Forecast"
          subtitle={
            fRun
              ? isAdmin
                ? `Model: ${fRun.model_name} · MAE ${money(fRun.mae)} · WAPE ${fRun.wape_pct}% · 80% coverage ${fRun.interval_coverage_pct}%`
                : "14-day sales outlook · 80% prediction interval"
              : "14-day sales outlook & human-approved reorder recommendations"
          }
          action={
            source !== "demo" ? (
              <button type="button" className="btn btn-primary" disabled={forecastBusy} onClick={handleGenerateForecast}>
                {forecastBusy ? "Generating…" : fRun ? "Refresh Forecast" : "Generate Forecast"}
              </button>
            ) : null
          }
        />
        {forecastOption ? (
          <EChartBox option={forecastOption} height={260} ariaLabel={`${orgName} sales forecast chart`} />
        ) : (
          <p className="muted small">
            No forecast run recorded for {orgCode} yet. Click Generate Forecast to create a 14-day sales outlook and 80% prediction interval.
          </p>
        )}

        <h3 className="small mt-3">Reorder Recommendations (Human Approval Required)</h3>
        <div className="scroll">
          <table>
            <thead><tr><th>Product</th><th className="r">On hand</th><th className="r">14d Demand</th><th className="r">Rec. Qty</th><th>Status</th><th>Action</th></tr></thead>
            <tbody>
              {(riskState.reorders || []).map((r) => (
                <tr key={r.rec_id}>
                  <td>{r.product_name}</td>
                  <td className="r">{countFmt(r.on_hand)}</td>
                  <td className="r">{r.forecast_demand_14d}</td>
                  <td className="r"><strong>{countFmt(r.recommended_qty)}</strong></td>
                  <td><StatusBadge value={r.status === "approved" ? "ok" : r.status === "rejected" ? "error" : "warning"} label={r.status} /></td>
                  <td>
                    {r.status === "pending" ? (
                      <div className="olap-row" style={{ gap: "4px" }}>
                        <button type="button" className="btn btn-primary" disabled={reviewBusy} onClick={() => reviewReorder(r.rec_id, "approved")}>Approve</button>
                        <button type="button" className="btn btn-secondary" disabled={reviewBusy} onClick={() => reviewReorder(r.rec_id, "rejected")}>Reject</button>
                      </div>
                    ) : "–"}
                  </td>
                </tr>
              ))}
              {!(riskState.reorders || []).length ? <tr><td colSpan={6} className="muted">No pending reorder recommendations.</td></tr> : null}
            </tbody>
          </table>
        </div>
      </section>
    </div>
  );
}


// "15 Dec 2023": dates in sentences, never raw ISO.
const MONTHS3 = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
function shortDayText(iso) {
  if (!iso) return "";
  const [y, m, d] = String(iso).slice(0, 10).split("-").map(Number);
  return `${d} ${MONTHS3[m - 1]} ${y}`;
}

// Units by day, week or month across the period, for a small bar chart. rows: [{ date, value }].
function bucketBars(rows, bounds) {
  const span = daysBetween(rows.length && bounds.allTime ? rows[0].date : bounds.from, bounds.to) + 1;
  const grain = resolveGrain("auto", span);
  const by = new Map();
  for (const r of rows) {
    const k = bucketKey(r.date, grain);
    by.set(k, (by.get(k) || 0) + Number(r.value || 0));
  }
  const keys = [...by.keys()].sort();
  const year = sameYearOf(keys);
  return { grain, labels: keys.map((k) => bucketLabel(k, grain, year)), values: keys.map((k) => by.get(k)) };
}

function UnitsBarChart({ rows, bounds, name, ariaLabel }) {
  const b = bucketBars(rows, bounds);
  if (!b.values.length) return null;
  return (
    <EChartBox
      height={240}
      ariaLabel={ariaLabel}
      option={{
        tooltip: { trigger: "axis", axisPointer: { type: "shadow" }, valueFormatter: (v) => `${Number(v).toLocaleString("en-PH")} units` },
        grid: { left: 8, right: 16, top: 16, bottom: 8, containLabel: true },
        xAxis: { type: "category", data: b.labels, axisLabel: { hideOverlap: true } },
        yAxis: { type: "value" },
        series: [{ name, type: "bar", barMaxWidth: 28, data: b.values }],
      }}
    />
  );
}

// Supplier deliveries for the days of the period (or all time when the daily view is not in the database yet).
function SuppliersCard({ orgName, stockState, periodText, bounds }) {
  const rows = stockState.daily ? suppliersForPeriod(stockState.receiptDays) : stockState.receiptsAll;
  const scope = stockState.daily ? periodText : "all time";
  const latest = stockState.receiptsAll.reduce((m, s) => (s.latest_receipt_date && (!m || s.latest_receipt_date > m) ? s.latest_receipt_date : m), null);
  const daily = (stockState.receiptDays || []).map((r) => ({ date: r.receipt_date, value: r.received_qty }));
  return (
    <div className="grid-2" style={{ alignItems: "start" }}>
      <section className="card">
        <CardHead
          title={`Suppliers & Inbound Receipts (${orgName})`}
          subtitle={rows.length ? `${countFmt(rows.length)} supplier${rows.length === 1 ? "" : "s"} delivered, ${scope}` : scope}
        />
        {rows.length ? (
          <div className="scroll">
            <table>
              <thead>
                <tr><th>Supplier</th><th className="r">Lines</th><th className="r">Received</th><th className="r">Damaged</th><th className="r">Avg delay</th><th>Latest receipt</th></tr>
              </thead>
              <tbody>
                {rows.map((s) => (
                  <tr key={`${s.supplier_id ?? ""}-${s.supplier_name}`}>
                    <td><strong>{s.supplier_name}</strong></td>
                    <td className="r">{countFmt(s.receipt_lines)}</td>
                    <td className="r">{countFmt(s.total_received_qty)}</td>
                    <td className="r">{countFmt(s.total_damaged_qty)}</td>
                    <td className="r">{s.avg_delay_days == null ? "–" : `${s.avg_delay_days} d`}</td>
                    <td>{s.latest_receipt_date ? shortDayText(s.latest_receipt_date) : "–"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p className="muted small">No supplier deliveries in this period.{latest ? ` The latest delivery was on ${shortDayText(latest)}.` : ""}</p>
        )}
      </section>
      <section className="card">
        <CardHead title="Units received" subtitle={stockState.daily ? `By ${grainNoun(bucketBars(daily, bounds).grain)}, ${periodText}` : "By supplier, all time"} />
        {stockState.daily ? (
          daily.length ? (
            <UnitsBarChart rows={daily} bounds={bounds} name="Units received" ariaLabel={`${orgName} units received over time`} />
          ) : (
            <p className="muted small">Nothing was received in this period.</p>
          )
        ) : (
          <EChartBox
            height={260}
            ariaLabel={`${orgName} supplier received units chart`}
            option={{
              tooltip: { trigger: "axis", axisPointer: { type: "shadow" } },
              grid: { left: 16, right: 24, top: 16, bottom: 20, containLabel: true },
              xAxis: { type: "value" },
              yAxis: { type: "category", inverse: true, data: rows.slice(0, 10).map((s) => s.supplier_name) },
              series: [{ type: "bar", barMaxWidth: 22, data: rows.slice(0, 10).map((s) => s.total_received_qty) }],
            }}
          />
        )}
      </section>
    </div>
  );
}

// For an organization that sends stock movements but no supplier deliveries (KpopHAVEN, Dec 2026): the stock it
// added in the period, from its own movements, and one plain line on what it does not send.
function StockInCard({ orgName, stockState, periodText, bounds, isAdmin }) {
  const days = stockState.daily ? stockInDays(stockState.moveDays) : [];
  const units = days.reduce((a, d) => a + d.units, 0);
  const events = days.reduce((a, d) => a + d.events, 0);
  const lastAll = stockState.movesAll
    .filter((m) => isStockIn(m.movement_type) && Number(m.net_quantity_delta || 0) > 0)
    .reduce((m, x) => (x.latest_movement_at && (!m || x.latest_movement_at > m) ? x.latest_movement_at : m), null);
  return (
    <div className="grid-2" style={{ alignItems: "start" }}>
      <section className="card">
        <CardHead title={`Suppliers & Inbound Stock (${orgName})`} subtitle={`Stock added, ${stockState.daily ? periodText : "all time"}`} />
        <p className="small">
          {orgName} records stock added to its shelves but not the supplier deliveries behind it, so supplier names, delivery
          times and on-time rates are not available yet.
        </p>
        {stockState.daily ? (
          days.length ? (
            <div className="kpi-mini-grid mt-3" style={{ display: "grid", gridTemplateColumns: "repeat(3, minmax(0, 1fr))", gap: "12px" }}>
              <div><div className="muted small">Units added</div><strong>{countFmt(units)}</strong></div>
              <div><div className="muted small">Stock-in records</div><strong>{countFmt(events)}</strong></div>
              <div><div className="muted small">Days with stock added</div><strong>{countFmt(days.length)}</strong></div>
            </div>
          ) : (
            <p className="muted small mt-3">No stock was added in this period.{lastAll ? ` The last stock was added on ${shortDayText(lastAll)}.` : ""}</p>
          )
        ) : (
          <p className="muted small mt-3">{lastAll ? `The last stock was added on ${shortDayText(lastAll)}.` : ""}</p>
        )}
        {isAdmin ? (
          <p className="fine-print mt-3">
            Awaiting supplier receipts (Contract v1.4 purchase receipts) from {orgName}&apos;s data link. Its stock movements already arrive.
          </p>
        ) : null}
      </section>
      <section className="card">
        <CardHead title="Units added" subtitle={days.length ? `By ${grainNoun(bucketBars(days.map((d) => ({ date: d.date, value: d.units })), bounds).grain)}, ${periodText}` : periodText} />
        {days.length ? (
          <UnitsBarChart rows={days.map((d) => ({ date: d.date, value: d.units }))} bounds={bounds} name="Units added" ariaLabel={`${orgName} units added over time`} />
        ) : (
          <p className="muted small">No stock was added in this period.</p>
        )}
      </section>
    </div>
  );
}

// Stock movements by type for the days of the period (or all time when the daily view is not in the database yet).
function MovementsCard({ stockState, periodText }) {
  const rows = stockState.daily ? movementsForPeriod(stockState.moveDays) : stockState.movesAll;
  const latest = stockState.movesAll.reduce((m, x) => (x.latest_movement_at && (!m || x.latest_movement_at > m) ? x.latest_movement_at : m), null);
  return (
    <section className="card">
      <CardHead title="Inventory movements" subtitle={`Stock in and out by movement type, ${stockState.daily ? periodText : "all time"}`} />
      {rows.length ? (
        <div className="scroll">
          <table>
            <thead>
              <tr>
                <th>Movement type</th>
                <th className="r">Events</th>
                {stockState.daily ? <th className="r">Units in</th> : null}
                {stockState.daily ? <th className="r">Units out</th> : null}
                <th className="r">Net units</th>
                <th>Latest</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((m) => (
                <tr key={m.movement_type}>
                  <td><strong>{m.movement_type}</strong></td>
                  <td className="r">{countFmt(m.movement_count)}</td>
                  {stockState.daily ? <td className="r">{countFmt(m.units_in)}</td> : null}
                  {stockState.daily ? <td className="r">{countFmt(-m.units_out)}</td> : null}
                  <td className="r">{countFmt(m.net_quantity_delta)}</td>
                  <td>{m.latest_movement_date ? shortDayText(m.latest_movement_date) : m.latest_movement_at ? dateTimeLabel(m.latest_movement_at) : "–"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <p className="muted small">No stock movements in this period.{latest ? ` The latest was on ${shortDayText(latest)}.` : ""}</p>
      )}
    </section>
  );
}
