// Tests for reporting periods, time grains and the period-aware cards (lib/periods.js, lib/periodViews.js).
// No database, no browser:   node scripts/test_periods.mjs
//
// User request, 21 Dec 2026: every chart can show any date, day, month or year across the three years loaded.

import {
  MAX_DAYS,
  PERIOD_OPTIONS,
  autoGrain,
  bucketKey,
  bucketLabel,
  bucketPoints,
  bucketSeries,
  periodBounds,
  resolveGrain,
  sameYearOf,
  shiftYear,
  shownFrom,
  yearChoices,
} from "../lib/periods.js";
import { channelShares, isStockInType, movementsForPeriod, stockInDays, suppliersForPeriod, targetsInPeriod } from "../lib/periodViews.js";
import { periodKpis } from "../lib/executive.js";

let pass = 0;
let fail = 0;
function check(ok, name, detail = "") {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${!ok && detail ? `\n      ${detail}` : ""}`);
}
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const TODAY = "2026-12-21"; // yesterday = 20 Dec 2026

console.log("== A: periods");
{
  const keys = PERIOD_OPTIONS.map((p) => p.key);
  check(["7d", "30d", "90d", "365d", "mtd", "last_month", "ytd", "last_year", "all", "day", "month", "year", "custom"].every((k) => keys.includes(k)), "every kind of period is offered");

  const d30 = periodBounds("30d", TODAY);
  check(d30.from === "2026-11-21" && d30.to === "2026-12-20" && d30.days === 30, "last 30 days end yesterday", JSON.stringify(d30));
  check(d30.prevFrom === "2026-10-22" && d30.prevTo === "2026-11-20", "previous period is the 30 days right before");

  const mtd = periodBounds("mtd", TODAY);
  check(mtd.from === "2026-12-01" && mtd.to === "2026-12-20", "this month runs to yesterday");
  check(mtd.prevFrom === "2026-11-01" && mtd.prevTo === "2026-11-20", "this month is compared with the same days of last month");

  const lm = periodBounds("last_month", TODAY);
  check(lm.from === "2026-11-01" && lm.to === "2026-11-30" && lm.prevFrom === "2026-10-01" && lm.prevTo === "2026-10-30", "last month is the whole of November against October's first 30 days", JSON.stringify(lm));

  const ytd = periodBounds("ytd", TODAY);
  check(ytd.from === "2026-01-01" && ytd.to === "2026-12-20" && ytd.prevFrom === "2025-01-01" && ytd.prevTo === "2025-12-20", "this year so far against the same days of last year");

  const ly = periodBounds("last_year", TODAY);
  check(ly.from === "2025-01-01" && ly.to === "2025-12-31" && ly.prevFrom === "2024-01-01" && ly.prevTo === "2024-12-31", "last year is all of 2025 against 2024");

  const m = periodBounds("month", TODAY, { month: "2024-02" });
  check(m.from === "2024-02-01" && m.to === "2024-02-29" && m.days === 29, "a picked month covers every day of it (leap February)");
  check(m.prevFrom === "2024-01-01" && m.prevTo === "2024-01-29", "a picked month is compared with the month before");
  check(periodBounds("month", TODAY, { month: "2027-03" }).from === "2026-12-01", "a month that has not started falls back to this month");
  check(periodBounds("month", TODAY, { month: "2026-12" }).to === "2026-12-20", "the running month stops at yesterday");

  const y = periodBounds("year", TODAY, { year: "2024" });
  check(y.from === "2024-01-01" && y.to === "2024-12-31" && y.days === 366 && y.prevFrom === "2023-01-01", "a picked year covers it in full");
  check(periodBounds("year", TODAY, { year: "2026" }).to === "2026-12-20", "this year stops at yesterday");

  const day = periodBounds("day", TODAY, { day: "2025-03-01" });
  check(day.from === "2025-03-01" && day.to === "2025-03-01" && day.days === 1 && day.prevFrom === "2025-02-28", "one day against the day before");
  check(periodBounds("day", TODAY, { day: "2026-12-25" }).from === "2026-12-20", "a day after yesterday is moved back to yesterday");

  const c = periodBounds("custom", TODAY, { from: "2024-01-01", to: "2026-12-31" });
  check(c.from === "2024-01-01" && c.to === "2026-12-20", "custom dates stop at yesterday");
  check(periodBounds("custom", TODAY, { from: "2026-02-01", to: "2026-01-01" }).key === "30d", "custom dates in the wrong order fall back to 30 days");
  check(periodBounds("custom", TODAY, { from: "2010-01-01", to: "2026-12-20" }).days === MAX_DAYS, "no period is longer than the database answers (1,830 days)");

  const all = periodBounds("all", TODAY);
  check(all.allTime && all.noPrevious && all.days === MAX_DAYS && all.from <= "2023-12-01", "all time reaches back past the first data (Dec 2023)", JSON.stringify(all));
  check(!("2024-05-01" >= all.prevFrom && "2024-05-01" <= all.prevTo), "all time has an empty previous period");
  check(shownFrom(all, [{ full_date: "2024-01-01" }, { full_date: "2023-12-01" }]) === "2023-12-01", "all time charts start at the first day with data");
  check(shownFrom(d30, [{ full_date: "2026-12-01" }]) === d30.from, "other periods keep their own start");

  check(periodBounds("nope", TODAY).key === "30d", "an unknown option falls back to 30 days");
  check(eq(yearChoices(TODAY), ["2026", "2025", "2024", "2023"]), "years 2026 back to 2023 can be picked");
  check(shiftYear("2024-02-29") === "2023-02-28", "29 February a year back is 28 February");
}

console.log("== B: all time compares with nothing");
{
  const all = periodBounds("all", TODAY);
  const rows = [
    { org_code: "A", full_date: "2024-01-05", net_sales_php: 100, orders: 1, gross_php: 100 },
    { org_code: "A", full_date: "2026-12-05", net_sales_php: 300, orders: 3, gross_php: 300 },
  ];
  const k = periodKpis(rows, all);
  check(k.current.net_sales_php === 400, "all time adds up every day");
  check(k.compared.length === 0 && k.change.net_sales_php === null && k.why.A?.reason === "all_time", "all time shows no growth, and says why", JSON.stringify(k.why));
  const ly = periodBounds("last_year", TODAY);
  const rows2 = [
    { org_code: "A", full_date: "2025-03-01", net_sales_php: 200, orders: 2, gross_php: 200 },
    { org_code: "A", full_date: "2024-03-01", net_sales_php: 100, orders: 1, gross_php: 100 },
  ];
  const k2 = periodKpis(rows2, ly, { A: { first: "2024-01-01", last: "2026-12-20" } });
  check(Math.abs(k2.change.net_sales_php - 1) < 1e-9, "last year against the year before: +100%", JSON.stringify(k2.change));
}

console.log("== C: time grains");
{
  check(autoGrain(1) === "day" && autoGrain(62) === "day" && autoGrain(90) === "week" && autoGrain(366) === "month" && autoGrain(1100) === "month", "auto: day to two months, week to half a year, then month");
  check(resolveGrain("year", 30) === "year" && resolveGrain("auto", 30) === "day", "a chosen grain wins over auto");
  check(bucketKey("2026-12-20", "week") === "2026-12-14" && bucketKey("2026-12-21", "week") === "2026-12-21", "a week starts on Monday");
  check(bucketKey("2026-08-15", "quarter") === "2026-Q3" && bucketKey("2026-08-15", "month") === "2026-08" && bucketKey("2026-08-15", "year") === "2026", "month, quarter and year keys");
  check(bucketLabel("2025-12", "month") === "Dec 2025" && bucketLabel("2025-Q4", "quarter") === "Q4 2025" && bucketLabel("2025", "year") === "2025", "month, quarter and year labels");
  check(bucketLabel("2026-12-14", "week", "2026") === "Week of 14 Dec" && bucketLabel("2025-12-14", "day", "2026") === "14 Dec 2025", "the year shows unless the chart is inside it");
  check(sameYearOf(["2026-01", "2026-12"]) === "2026" && sameYearOf(["2025-12", "2026-01"]) === null, "one year or several");

  const b = bucketPoints(["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02"], [1, null, 2, 3], "month");
  check(eq(b.keys, ["2026-11", "2026-12"]) && eq(b.values, [1, 5]), "days add up into months; a missing day counts as nothing");
  const gap = bucketPoints(["2026-11-29", "2026-11-30", "2026-12-01"], [null, null, 4], "month");
  check(gap.values[0] === null && gap.values[1] === 4, "a month with no data at all stays a gap, never zero");

  const dates = [];
  for (let d = new Date(Date.UTC(2023, 11, 1)); d <= new Date(Date.UTC(2026, 11, 20)); d.setUTCDate(d.getUTCDate() + 1)) dates.push(d.toISOString().slice(0, 10));
  const series = [{ org_code: "A", points: dates.map(() => 10), through: "2026-12-10" }];
  const s = bucketSeries({ dates, series }, "month");
  check(s.dates.length === 37 && s.dates[0] === "2023-12" && s.dates[36] === "2026-12", "three years of days become 37 months", String(s.dates.length));
  check(s.series[0].points[0] === 310 && s.series[0].max === 310, "a 31-day month adds 31 days");
  check(s.series[0].through === "2026-12" && s.series[0].throughDay === "2026-12-10", "the newest data day maps to its month and keeps the day");
  const yr = bucketSeries({ dates, series }, "year");
  check(eq(yr.dates, ["2023", "2024", "2025", "2026"]) && yr.series[0].points[1] === 3660, "by year: 2024 has 366 days");
  const total = s.series[0].points.reduce((a, v) => a + v, 0);
  check(total === dates.length * 10, "bucketing never changes the total");
}

console.log("== D: period-aware cards");
{
  const targets = [
    { org_code: "A", year_month: "2026-12", metric: "net_sales" },
    { org_code: "A", year_month: "2026-11", metric: "net_sales" },
    { org_code: "A", year_month: "2025-06", metric: "net_sales" },
    { org_code: "A", year_month: "2025-05", metric: "net_sales" },
    { org_code: "B", year_month: "2025-06", metric: "net_sales" },
    { org_code: "A", year_month: "2025-06", metric: "orders" },
  ];
  const y25 = targetsInPeriod(targets, periodBounds("year", TODAY, { year: "2025" }), { perOrg: 6, fallback: 2 });
  check(y25.inPeriod && eq(y25.rows.map((t) => `${t.org_code}${t.year_month}`), ["A2025-06", "A2025-05", "B2025-06"]), "a year shows that year's target months, net sales only", JSON.stringify(y25.rows));
  const old = targetsInPeriod(targets, periodBounds("year", TODAY, { year: "2023" }), { perOrg: 6, fallback: 2 });
  check(!old.inPeriod && eq(old.rows.map((t) => t.year_month), ["2026-12", "2026-11", "2025-06"]), "no target in the period: the latest months, and it says so");
  const capped = targetsInPeriod(targets, periodBounds("all", TODAY), { orgCode: "A", perOrg: 2 });
  check(capped.rows.length === 2 && capped.more, "at most perOrg months, with a note that there are more");

  const ch = channelShares([
    { organization: "A", channel: "Online", net_sales: 75, orders: 3 },
    { organization: "A", channel: "Store", net_sales: 25, orders: 1 },
    { organization: "B", channel: "Online", net_sales: 10, orders: 1 },
  ]);
  check(ch.stores.length === 2 && ch.stores[0].parts[0].share === 75 && ch.stores[0].parts[1].share === 25, "channel shares are of each organization's own sales in the period");
  check(channelShares([{ organization: "A", channel: "Online", net_sales: 5 }], "B").stores.length === 0, "the organization filter applies");

  const sup = suppliersForPeriod([
    { supplier_id: "1", supplier_name: "HYBE", receipt_date: "2024-01-02", receipt_lines: 2, received_qty: 50, damaged_qty: 1, delay_days_sum: 4, delay_count: 2 },
    { supplier_id: "1", supplier_name: "HYBE", receipt_date: "2024-03-02", receipt_lines: 1, received_qty: 20, damaged_qty: 0, delay_days_sum: 0, delay_count: 0 },
    { supplier_id: "2", supplier_name: "Fantagio", receipt_date: "2024-02-01", receipt_lines: 1, received_qty: 5, damaged_qty: 0 },
  ]);
  check(sup.length === 2 && sup[0].supplier_name === "HYBE" && sup[0].total_received_qty === 70 && sup[0].receipt_lines === 3, "deliveries add up per supplier, most units first");
  check(sup[0].latest_receipt_date === "2024-03-02" && sup[0].first_receipt_date === "2024-01-02" && sup[0].avg_delay_days === 2, "latest delivery and average delay");
  check(sup[1].avg_delay_days === null, "no promised date: no delay shown");

  const days = [
    { movement_type: "adjustment", movement_date: "2024-01-01", movement_count: 3, net_quantity_delta: 30, units_in: 30, units_out: 0 },
    { movement_type: "sale", movement_date: "2024-01-01", movement_count: 5, net_quantity_delta: -6, units_in: 0, units_out: -6 },
    { movement_type: "reservation", movement_date: "2024-01-02", movement_count: 5, net_quantity_delta: 0, units_in: 0, units_out: 0 },
    { movement_type: "adjustment", movement_date: "2024-01-03", movement_count: 1, net_quantity_delta: 10, units_in: 10, units_out: 0 },
  ];
  const mv = movementsForPeriod(days);
  check(mv.find((m) => m.movement_type === "adjustment").units_in === 40 && mv.find((m) => m.movement_type === "sale").units_out === -6, "movements add up per type");
  check(isStockInType("adjustment") && isStockInType("Purchase") && isStockInType("purchase_receipt") && !isStockInType("Sale") && !isStockInType("Customer Return") && !isStockInType("Transfer") && !isStockInType("reservation"), "stock in: purchases, receipts and adjustments; not sales, returns, transfers or reservations");
  const si = stockInDays(days);
  check(eq(si, [{ date: "2024-01-01", units: 30, events: 3 }, { date: "2024-01-03", units: 10, events: 1 }]), "stock added per day, for an organization without supplier deliveries", JSON.stringify(si));
}

console.log(`\n${pass} passed, ${fail} failed`);
if (fail) process.exit(1);
