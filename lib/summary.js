// Pure functions that turn raw rows from the api_<org> views into dashboard numbers.
// Kept free of any Supabase or React code so they are easy to test.

const DAY = 86400000;
const toUTC = (d) => Date.parse(`${d}T00:00:00Z`);
const num = (v) => Number(v) || 0;
const add = (obj, key, v) => {
  obj[key] = (obj[key] || 0) + v;
};
// Dates in the data are Philippine business dates.
const manilaDate = (ts) => new Date(ts).toLocaleDateString("en-CA", { timeZone: "Asia/Manila" });

export function summarize({ totals, targets, expenses, returns, products, snapshot }) {
  const rows = (totals || [])
    .map((r) => ({ date: r.control_date, sales: num(r.net_sales), lines: num(r.order_lines) }))
    .sort((a, b) => (a.date < b.date ? -1 : 1));
  if (!rows.length) return null;

  const latestDate = rows[rows.length - 1].date;
  const latestMonth = latestDate.slice(0, 7);
  const end = toUTC(latestDate);

  const sumRange = (fromMs, toMs) =>
    rows
      .filter((r) => {
        const t = toUTC(r.date);
        return t >= fromMs && t <= toMs;
      })
      .reduce((s, r) => s + r.sales, 0);

  const last30 = sumRange(end - 29 * DAY, end);
  const prev30 = sumRange(end - 59 * DAY, end - 30 * DAY);
  const change = prev30 > 0 ? last30 / prev30 - 1 : null;

  const salesByMonth = {};
  const linesByMonth = {};
  rows.forEach((r) => {
    add(salesByMonth, r.date.slice(0, 7), r.sales);
    add(linesByMonth, r.date.slice(0, 7), r.lines);
  });

  const targetByMonth = {};
  (targets || []).forEach((t) => {
    if (t.metric === "net_sales") add(targetByMonth, String(t.target_month).slice(0, 7), num(t.target_amount));
  });

  const expensesByMonth = {};
  (expenses || []).forEach((e) => add(expensesByMonth, String(e.expense_date).slice(0, 7), num(e.amount)));

  const refundsByMonth = {};
  const reasonMap = {};
  const reasonFrom = end - 89 * DAY;
  (returns || []).forEach((r) => {
    const d = manilaDate(r.returned_at);
    add(refundsByMonth, d.slice(0, 7), num(r.refund_amount));
    if (toUTC(d) >= reasonFrom && toUTC(d) <= end) {
      const key = r.reason || "Unspecified";
      reasonMap[key] = reasonMap[key] || { reason: key, count: 0, amount: 0 };
      reasonMap[key].count += 1;
      reasonMap[key].amount += num(r.refund_amount);
    }
  });
  const reasons = Object.values(reasonMap).sort((a, b) => b.amount - a.amount);

  const months = Object.keys(salesByMonth)
    .sort()
    .slice(-12)
    .map((m) => ({
      month: m,
      sales: salesByMonth[m],
      lines: linesByMonth[m] || 0,
      target: targetByMonth[m] ?? null,
      attainment: targetByMonth[m] ? salesByMonth[m] / targetByMonth[m] : null,
      expenses: expensesByMonth[m] || 0,
      refunds: refundsByMonth[m] || 0,
    }));

  const mtd = salesByMonth[latestMonth] || 0;
  const target = targetByMonth[latestMonth] ?? null;

  const names = {};
  (products || []).forEach((p) => {
    names[p.source_product_id] = p.product_name || p.sku || p.source_product_id;
  });
  const snapRows = (snapshot?.rows || []).map((s) => {
    const available = num(s.quantity_on_hand) - num(s.quantity_reserved);
    return {
      id: s.source_product_id,
      name: names[s.source_product_id] || s.source_product_id,
      onHand: num(s.quantity_on_hand),
      reserved: num(s.quantity_reserved),
      available,
      reorder: num(s.reorder_level),
      gap: available - num(s.reorder_level),
    };
  });
  const low = snapRows.filter((s) => s.available <= s.reorder).sort((a, b) => a.gap - b.gap);

  return {
    latestDate,
    latestMonth,
    last30,
    prev30,
    change,
    mtd,
    target,
    attainment: target ? mtd / target : null,
    expensesMonth: expensesByMonth[latestMonth] || 0,
    refundsMonth: refundsByMonth[latestMonth] || 0,
    months,
    daily: rows.slice(-60),
    reasons,
    stock: {
      date: snapshot?.date || null,
      total: snapRows.length,
      lowCount: low.length,
      items: low.slice(0, 10),
    },
  };
}
