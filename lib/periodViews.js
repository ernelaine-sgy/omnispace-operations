// Period-aware views for the cards that used to show only the latest month (BI Analytics and Organizations).
// Plain functions, tested in scripts/test_periods.mjs.

// Net sales targets for the months a period touches, newest first, at most perOrg per organization. A period that
// touches no target month (for example one older than the first target) falls back to each organization's latest
// `fallback` months, and says so (inPeriod: false), so the card is never empty without a reason.
// targets: v_target_vs_actual rows ({ org_code, year_month 'YYYY-MM', metric, ... }).
export function targetsInPeriod(targets, bounds, { orgFilter = "ALL", perOrg = 6, fallback = 2, orgCode = null } = {}) {
  const want = (t) =>
    t.metric === "net_sales" && (orgCode ? t.org_code === orgCode : orgFilter === "ALL" || t.org_code === orgFilter);
  const rows = (targets || []).filter(want).sort((a, b) => String(b.year_month).localeCompare(String(a.year_month)));
  const fromYm = String(bounds.from).slice(0, 7);
  const toYm = String(bounds.to).slice(0, 7);
  const inRange = rows.filter((t) => String(t.year_month) >= fromYm && String(t.year_month) <= toYm);
  const source = inRange.length ? inRange : rows;
  const limit = inRange.length ? perOrg : fallback;
  const byOrg = new Map();
  let more = false;
  for (const t of source) {
    const list = byOrg.get(t.org_code) || [];
    if (list.length < limit) list.push(t);
    else if (inRange.length) more = true;
    byOrg.set(t.org_code, list);
  }
  return { rows: [...byOrg.values()].flat(), inPeriod: inRange.length > 0, more, perOrg };
}

// Channel shares per organization from api.olap rows grouped by organization and channel for the exact days of
// the period ({ organization: org_code, channel, net_sales, orders }). Shares are of each organization's own sales
// before returns, in percent.
export function channelShares(rows, orgFilter = "ALL") {
  const byOrg = new Map();
  for (const r of rows || []) {
    const code = r.organization;
    if (!code || (orgFilter !== "ALL" && code !== orgFilter)) continue;
    const list = byOrg.get(code) || [];
    list.push({ channel: r.channel || "Not recorded", net: Number(r.net_sales || 0), orders: Number(r.orders || 0) });
    byOrg.set(code, list);
  }
  const stores = [...byOrg.entries()]
    .sort((a, b) => a[0].localeCompare(b[0]))
    .map(([code, parts]) => {
      const total = parts.reduce((a, p) => a + p.net, 0);
      return {
        code,
        total,
        parts: parts
          .map((p) => ({ ...p, share: total > 0 ? Number(((p.net * 100) / total).toFixed(2)) : 0 }))
          .sort((x, y) => String(x.channel).localeCompare(String(y.channel))),
      };
    });
  return { stores };
}

// ---------------------------------------------------------------- suppliers and stock movements (Contract v1.4)

// Supplier deliveries in the period, from api.v_v14_receipts_daily rows (one per day and supplier), one row per
// supplier with the shape of api.v_v14_supplier_receipts, most units first.
export function suppliersForPeriod(days) {
  const by = new Map();
  for (const r of days || []) {
    const k = `${r.supplier_id ?? ""}|${r.supplier_name ?? ""}`;
    const s = by.get(k) || {
      supplier_id: r.supplier_id ?? null,
      supplier_name: r.supplier_name || "Unknown supplier",
      receipt_lines: 0,
      total_received_qty: 0,
      total_damaged_qty: 0,
      first_receipt_date: null,
      latest_receipt_date: null,
      delaySum: 0,
      delayCount: 0,
    };
    s.receipt_lines += Number(r.receipt_lines || 0);
    s.total_received_qty += Number(r.received_qty || 0);
    s.total_damaged_qty += Number(r.damaged_qty || 0);
    s.delaySum += Number(r.delay_days_sum || 0);
    s.delayCount += Number(r.delay_count || 0);
    if (r.receipt_date && (!s.first_receipt_date || r.receipt_date < s.first_receipt_date)) s.first_receipt_date = r.receipt_date;
    if (r.receipt_date && (!s.latest_receipt_date || r.receipt_date > s.latest_receipt_date)) s.latest_receipt_date = r.receipt_date;
    by.set(k, s);
  }
  return [...by.values()]
    .map(({ delaySum, delayCount, ...s }) => ({ ...s, avg_delay_days: delayCount ? Number((delaySum / delayCount).toFixed(1)) : null }))
    .sort((a, b) => b.total_received_qty - a.total_received_qty || a.supplier_name.localeCompare(b.supplier_name));
}

// Stock movements in the period, from api.v_v14_movements_daily rows, one row per movement type.
export function movementsForPeriod(days) {
  const by = new Map();
  for (const r of days || []) {
    const m = by.get(r.movement_type) || { movement_type: r.movement_type, movement_count: 0, net_quantity_delta: 0, units_in: 0, units_out: 0, latest_movement_date: null };
    m.movement_count += Number(r.movement_count || 0);
    m.net_quantity_delta += Number(r.net_quantity_delta || 0);
    m.units_in += Number(r.units_in || 0);
    m.units_out += Number(r.units_out || 0);
    if (!m.latest_movement_date || r.movement_date > m.latest_movement_date) m.latest_movement_date = r.movement_date;
    by.set(r.movement_type, m);
  }
  return [...by.values()].sort((a, b) => b.movement_count - a.movement_count);
}

// Movements that put stock on the shelves from outside: purchases, receipts, restocks, opening stock and stock
// adjustments upward. Sales, returns, reservations and transfers between branches are not stock received.
export const isStockInType = (type) => !/sale|return|reserv|transfer|damage/i.test(String(type || ""));

// Stock received per day in the period (units added by stock-in movements), for an organization that records no
// supplier deliveries: [{ date, units, events }] by day, oldest first.
export function stockInDays(days) {
  const by = new Map();
  for (const r of days || []) {
    if (!isStockInType(r.movement_type) || !(Number(r.units_in || 0) > 0)) continue;
    const d = by.get(r.movement_date) || { date: r.movement_date, units: 0, events: 0 };
    d.units += Number(r.units_in || 0);
    d.events += Number(r.movement_count || 0);
    by.set(r.movement_date, d);
  }
  return [...by.values()].sort((a, b) => a.date.localeCompare(b.date));
}
