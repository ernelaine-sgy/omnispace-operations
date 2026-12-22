// Tests for the Executive View's logic (lib/executive.js). No database, no browser.
//
//   node scripts/test_executive_view.mjs
//
// Fixtures copy the shape of the api views (v_organizations, v_org_connections, v_sync_checkpoints, v_sync_batches,
// v_reconciliation, v_daily_kpis). Part C mirrors the situation the live central project showed on 18 Dec 2026
// (one store with older data and held records, one with old mismatches) so the page says what an admin would say.

import { comparisonPanels,
  EXEC_RANGES,
  agoLabel,
  buildExecutiveView,
  dailySeriesWithGaps,
  execBounds,
  headline,
  mismatchesByOrg,
  periodKpis,
  storeHealth,
  storeSales,
  dailySeriesByOrg,
  comparability,
  shortDay,
  monthToDate,
  movingAverage,
  stockRisks,
  attentionItems,
  warehouseFreshness,
  freshnessByOrg,
} from "../lib/executive.js";
import { HOME_PATH, NAV, groupOf, homeFor, navFor, navGroupsFor } from "../lib/config.js";
import { buildAdminOverview, dailyRunOutcomes, manilaDay, runSummary } from "../lib/adminOverview.js";
import { addDays } from "../lib/olap.js";
import { summarizeDailyKpis } from "../lib/kpiMath.js";
import { monthStartBack, recognizedRows, targetsAfterReturns } from "../lib/decision.js";

let pass = 0;
let fail = 0;
function check(ok, name, detail = "") {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${!ok && detail ? `\n      ${detail}` : ""}`);
}
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const near = (a, b, eps = 1e-9) => a != null && b != null && Math.abs(a - b) < eps;

const NOW = new Date("2026-12-18T14:00:00Z");
const TODAY = "2026-12-18";
const hoursAgo = (h) => new Date(NOW.getTime() - h * 3600000).toISOString();

function day(org_code, full_date, net, orders, extra = {}) {
  return {
    full_date,
    org_code,
    orders,
    lines: orders,
    units: orders,
    net_sales_php: net,
    net_sales_costed_php: extra.costed ?? 0,
    gross_profit_php: extra.gp ?? null,
    cogs_php: extra.cogs ?? null,
    ...extra,
  };
}

// ======================================================== A: small rules
console.log("== A: periods, freshness, labels");
{
  const b = execBounds("7d", TODAY);
  check(b.from === "2026-12-11" && b.to === "2026-12-17", "7-day period ends on the latest complete day (yesterday) and has 7 days", JSON.stringify(b));
  check(b.prevTo === "2026-12-10" && b.prevFrom === "2026-12-04", "previous period is the 7 days right before");
  check(execBounds("nope", TODAY).days === 30, "unknown period falls back to 30 days");
  // User request, 21 Dec 2026: any day, month or year, all time and custom dates, the same list as every screen.
  check(["7d", "30d", "90d", "mtd", "last_month", "ytd", "last_year", "all", "day", "month", "year", "custom"].every((k) => EXEC_RANGES.some((r) => r.key === k)), "every period is offered: rolling, month, year, day, all time, custom");

  check(warehouseFreshness(hoursAgo(1), NOW).state === "fresh", "1 h old sync is fresh");
  check(warehouseFreshness(hoursAgo(4), NOW).state === "aging", "4 h old sync is a little behind");
  check(warehouseFreshness(hoursAgo(7), NOW).state === "stale", "7 h old sync is out of date");
  check(warehouseFreshness(null, NOW).state === "unknown", "no sync at all is unknown, not fresh");
  // Database update 59: the newest time new records arrived is carried separately and never changes the state.
  const fw = warehouseFreshness(hoursAgo(0.2), NOW, hoursAgo(20));
  check(fw.state === "fresh" && fw.newestAt === hoursAgo(20), "a sync that ran recently is on time, and the newest-data time is kept apart", JSON.stringify(fw));
  check(warehouseFreshness(hoursAgo(1), NOW).newestAt === null, "without update 59 there is no newest-data time (never invented)");
  check(freshnessByOrg(null) === null && freshnessByOrg([{ org_code: "PSG", newest_data_at: "x" }]).PSG.newest_data_at === "x", "freshness rows are keyed by organization");

  check(agoLabel(hoursAgo(0.5), NOW) === "30 min ago", "minutes label");
  check(agoLabel(hoursAgo(5), NOW) === "5 h ago", "hours label");
  check(agoLabel(hoursAgo(72), NOW) === "3 days ago", "days label");
  check(agoLabel(null, NOW) === "never", "never synced label");
}

// ======================================================== B: store health
console.log("== B: store health");
const ORG = (org_code, extra = {}) => ({ org_key: 1, org_code, org_name: `${org_code} store`, is_active: true, registry_status: "approved", ...extra });
{
  const ok = storeHealth({
    org: ORG("AAA"),
    connection: { org_code: "AAA", is_enabled: true, last_success_at: hoursAgo(1), last_check_result: "ok" },
    batches: [{ org_code: "AAA", entity: "order_lines", status: "succeeded", finished_at: hoursAgo(1) }],
    openHeld: 0,
    mismatches: { count: 0 },
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(ok.state === "healthy" && ok.reasons.length === 0, "fresh store with nothing open is healthy", JSON.stringify(ok.reasons));

  const pending = storeHealth({ org: ORG("PEND", { registry_status: "pending", is_active: false }), today: TODAY, now: NOW });
  check(pending.state === "not_live" && /approval/.test(pending.reasons[0]), "pending store is not live yet");

  const never = storeHealth({ org: ORG("NEW"), connection: { org_code: "NEW", is_enabled: true }, today: TODAY, now: NOW });
  check(never.state === "not_live" && /no data/.test(never.reasons[0]), "connected but never synced is not live yet");

  const stale = storeHealth({
    org: ORG("OLD"),
    connection: { org_code: "OLD", is_enabled: true, last_success_at: hoursAgo(9) },
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(stale.state === "attention" && /9 h ago/.test(stale.reasons[0]), "sync older than 6 h needs attention");

  const failed = storeHealth({
    org: ORG("F"),
    connection: { org_code: "F", is_enabled: true, last_success_at: hoursAgo(1) },
    batches: [
      { org_code: "F", entity: "order_lines", status: "failed", finished_at: hoursAgo(2) },
      { org_code: "F", entity: "order_lines", status: "succeeded", finished_at: hoursAgo(5) },
      { org_code: "F", entity: "products", status: "succeeded", finished_at: hoursAgo(1) },
      { org_code: "OTHER", entity: "products", status: "failed", finished_at: hoursAgo(1) },
    ],
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(failed.reasons.length === 1 && /order lines sync failed/.test(failed.reasons[0]), "only the newest batch per entity counts, other stores ignored", JSON.stringify(failed.reasons));

  const recovered = storeHealth({
    org: ORG("R"),
    connection: { org_code: "R", is_enabled: true, last_success_at: hoursAgo(1) },
    batches: [
      { org_code: "R", entity: "order_lines", status: "failed", finished_at: hoursAgo(5) },
      { org_code: "R", entity: "order_lines", status: "succeeded", finished_at: hoursAgo(1) },
    ],
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(recovered.state === "healthy", "an older failure followed by success is healthy");

  const hidden = storeHealth({
    org: ORG("H"),
    connection: { org_code: "H", is_enabled: true, last_success_at: hoursAgo(1) },
    batches: null,
    openHeld: null,
    mismatches: null,
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(hidden.state === "healthy" && hidden.details.openHeld === null, "reads the role cannot see stay unknown, never zero or bad");

  const lag = storeHealth({
    org: ORG("L"),
    connection: { org_code: "L", is_enabled: true, last_success_at: hoursAgo(1) },
    lastDataDay: addDays(TODAY, -3),
    today: TODAY,
    now: NOW,
  });
  check(lag.state === "attention" && /No sales data after 15 Dec/.test(lag.reasons[0]), "newest sales day 3 days old needs attention");
  const lagOk = storeHealth({
    org: ORG("L2"),
    connection: { org_code: "L2", is_enabled: true, last_success_at: hoursAgo(1) },
    lastDataDay: addDays(TODAY, -2),
    today: TODAY,
    now: NOW,
  });
  check(lagOk.state === "healthy", "2-day-old newest sales day is still fine");

  const off = storeHealth({
    org: ORG("OFF"),
    connection: { org_code: "OFF", is_enabled: false, last_success_at: hoursAgo(1) },
    lastDataDay: TODAY,
    today: TODAY,
    now: NOW,
  });
  check(off.state === "attention" && /switched off/.test(off.reasons[0]), "switched-off connection needs attention");

  const mm = mismatchesByOrg([
    { org_code: "Z", control_date: "2023-12-17", status: "mismatch" },
    { org_code: "Z", control_date: "2023-12-15", status: "mismatch" },
    { org_code: "Z", control_date: "2024-01-15", status: "match" },
    { org_code: "P", control_date: "2026-12-18", status: "matched" },
  ]);
  check(eq(mm, { Z: { count: 2, oldest: "2023-12-15", newest: "2023-12-17" } }), "mismatch summary counts only mismatches (live 'match' and demo 'matched' both ignored)", JSON.stringify(mm));
  check(mismatchesByOrg(null) === null, "no reconciliation access gives null, not an empty pass");

  check(headline([ok]).text === "All 1 live organization is healthy." && headline([ok]).tone === "good", "headline when all is well");
  check(headline([ok, stale, pending]).text === "1 of 2 live organizations needs attention. 1 more is not live yet.", "headline counts only live stores", headline([ok, stale, pending]).text);
  check(headline([pending]).text === "No organization is sending data yet. 1 more is not live yet.", "headline with nothing live");
}

// ======================================================== C: numbers
console.log("== C: KPIs, fair change, gaps");
{
  const b = execBounds("7d", TODAY);
  const rows = [];
  // A: 1000/day in both periods; B: 500/day now, 400/day before; C: only in the current period
  for (let i = 0; i < 7; i += 1) {
    rows.push(day("A", addDays(b.from, i), 1000, 10, { costed: 1000, gp: 300, cogs: 700 }));
    rows.push(day("A", addDays(b.prevFrom, i), 1000, 10, { costed: 1000, gp: 300, cogs: 700 }));
    rows.push(day("B", addDays(b.from, i), 500, 5));
    rows.push(day("B", addDays(b.prevFrom, i), 400, 4));
    rows.push(day("C", addDays(b.from, i), 9999, 50));
  }
  const k = periodKpis(rows, b);
  check(k.current.net_sales_php === 7 * (1000 + 500 + 9999), "net sales sums every store in the period");
  check(eq(k.compared, ["A", "B"]) && eq(k.notCompared, ["C"]), "store with sales in only one period is left out of the change");
  check(near(k.change.net_sales_php, (7 * 1500 - 7 * 1400) / (7 * 1400)), "change uses only stores in both periods", String(k.change.net_sales_php));
  check(near(k.current.gross_margin_pct, 30), "gross margin uses only sales that have a cost (A1)", String(k.current.gross_margin_pct));
  check(near(k.current.cost_coverage_pct, (7000 * 100) / (7 * 11499)), "cost coverage is costed sales over all sales");

  const none = periodKpis(rows.filter((r) => r.full_date >= b.from), b);
  check(none.change.net_sales_php === null && none.compared.length === 0, "no previous data means no change shown, not +100%");

  const s = dailySeriesWithGaps([day("A", "2026-12-16", 10, 1), day("B", "2026-12-16", 5, 1), day("A", "2026-12-18", 7, 1)], "2026-12-16", "2026-12-18");
  check(s.length === 3, "one point per day");
  check(s[0].net_sales_php === 15 && s[0].stores === 2, "days add up across stores");
  check(s[1].net_sales_php === null, "a day with no data is a gap, not zero");

  const bo = dailySeriesByOrg([day("A", "2026-12-16", 10, 1), day("B", "2026-12-17", 5, 1)], "2026-12-16", "2026-12-17", ["A", "B", "C"]);
  check(eq(bo.series.map((x) => x.org_code), ["A", "B"]), "one line per store, stores with no sales left out");
  check(eq(bo.series[0].points, [10, null]) && eq(bo.series[1].points, [null, 5]), "each store's missing day is a break in its line");
}

// ======================================================== D: whole page, live-like situation (18 Dec 2026)
console.log("== D: whole page with a live-like situation");
{
  const b = execBounds("30d", TODAY);
  const organizations = [
    { org_key: 1, org_code: "PSG", org_name: "ProSportsGear PH", is_active: true, registry_status: "provisional" },
    { org_key: 2, org_code: "KPOP", org_name: "KpopHAVEN PH", is_active: true, registry_status: "approved" },
    { org_key: 3, org_code: "ZPU", org_name: "ZPU Computers PH", is_active: true, registry_status: "provisional" },
    { org_key: 4, org_code: "NEW", org_name: "Next store", is_active: false, registry_status: "pending" },
  ];
  const connections = [
    { org_code: "PSG", is_enabled: true, last_success_at: hoursAgo(1), last_check_result: "ok" },
    { org_code: "KPOP", is_enabled: true, last_success_at: hoursAgo(1), last_check_result: "ok" },
    { org_code: "ZPU", is_enabled: true, last_success_at: hoursAgo(0.1), last_check_result: "ok" },
  ];
  const dailyKpis = [];
  for (let d = b.prevFrom; d <= TODAY; d = addDays(d, 1)) {
    if (d <= "2026-12-01") {
      dailyKpis.push(day("PSG", d, 1500000, 300));
      dailyKpis.push(day("KPOP", d, 1200000, 250));
    }
    if (d.endsWith("8")) dailyKpis.push(day("ZPU", d, 20000, 2));
  }
  const reconciliation = ["2023-12-15", "2023-12-17", "2023-12-18", "2023-12-24", "2023-12-27", "2023-12-29", "2023-12-31"].map((control_date) => ({
    org_code: "ZPU",
    control_date,
    status: "mismatch",
  }));
  const view = buildExecutiveView(
    {
      organizations,
      connections,
      checkpoints: [],
      batches: [],
      reconciliation,
      heldByOrg: { PSG: 22458, KPOP: 80, ZPU: 0, NEW: 0 },
      dailyKpis,
      lastDataDay: { PSG: "2026-12-01", KPOP: "2026-12-01", ZPU: "2026-12-18" },
    },
    { bounds: b, today: TODAY, now: NOW },
  );
  check(view.headline.text === "3 of 3 live organizations need attention. 1 more is not live yet.", "headline matches the live state", view.headline.text);
  const by = Object.fromEntries(view.health.map((s) => [s.org_code, s]));
  check(by.PSG.reasons.some((r) => /22,458 records are held/.test(r)), "PSG says how many records are held", JSON.stringify(by.PSG.reasons));
  check(by.KPOP.reasons.some((r) => /No sales data after 1 Dec/.test(r)), "KPOP says when its sales data stops", JSON.stringify(by.KPOP.reasons));
  check(by.ZPU.reasons.some((r) => /7 days' totals don't match the organization \(from 15 Dec 2023\)/.test(r)), "ZPU names its 7 old mismatches", JSON.stringify(by.ZPU.reasons));
  check(by.NEW.state === "not_live" && view.health[view.health.length - 1].org_code === "NEW", "pending store is listed last as not live");
  check(view.freshness.state === "fresh", "warehouse fresh when any store synced within 3 h");
  check(view.freshness.newestAt === null, "without freshness rows (before update 59) no newest-data time is shown");
  const view59 = buildExecutiveView(
    {
      organizations,
      connections,
      checkpoints: [],
      batches: [],
      dailyKpis,
      lastDataDay: { PSG: "2026-12-01", KPOP: "2026-12-01", ZPU: "2026-12-18" },
      freshness: [
        { org_code: "PSG", newest_data_at: hoursAgo(30), newest_sales_at: hoursAgo(30) },
        { org_code: "ZPU", newest_data_at: hoursAgo(9), newest_sales_at: hoursAgo(26) },
      ],
    },
    { bounds: b, today: TODAY, now: NOW },
  );
  check(view59.freshness.state === "fresh" && view59.freshness.newestAt === hoursAgo(9),
        "with update 59 the badge keeps the sync state and adds when new data last arrived (newest of any store)", JSON.stringify(view59.freshness));
  const by59 = Object.fromEntries(view59.health.map((s) => [s.org_code, s]));
  check(by59.ZPU.newestSalesAt === hoursAgo(26) && by59.KPOP.newestDataAt === null, "each store carries its own newest-data and newest-sales times");
  check(eq(view.kpis.compared, ["ZPU"]), "only stores whose data covers both periods are compared", JSON.stringify(view.kpis.compared));
  check(eq(view.kpis.notCompared, ["KPOP", "PSG"]) && view.kpis.why.KPOP.reason === "behind" && view.kpis.why.KPOP.day === "2026-12-01", "stores whose sales stop on 1 Dec are left out of the change, with the reason", JSON.stringify(view.kpis.why));
  check(view.kpis.current.net_sales_php > 0 && view.byOrg.series.find((x) => x.org_code === "KPOP")?.through === "2026-12-01", "their sales still count in the total, marked as ending on 1 Dec");
  check(view.series.length === 30 && view.series.some((p) => p.net_sales_php === null), "30 daily points with gaps where nothing arrived");
}

// ======================================================== E: store sales and navigation
console.log("== E: store sales, landing page and sidebar groups");
{
  const b = execBounds("7d", TODAY);
  const rows = [
    day("A", b.to, 600, 6, { costed: 600, gp: 120, cogs: 480 }),
    day("A", addDays(b.to, -1), 400, 4, { costed: 0 }),
    day("B", b.to, 1000, 10, { costed: 1000, gp: 500, cogs: 500 }),
    day("B", TODAY, 77777, 7),
    day("B", b.prevTo, 99999, 9),
  ];
  const ss = storeSales(rows, b);
  check(ss.A.net_sales_php === 1000 && ss.B.net_sales_php === 1000, "store sales count only the period (not today's unfinished day)");
  check(near(ss.A.share, 0.5) && near(ss.B.share, 0.5), "shares add up to the whole");
  check(near(ss.A.gross_margin_pct, 20), "store margin uses only its sales that have a cost (A1)", String(ss.A.gross_margin_pct));
  check(storeSales([], b).A === undefined, "a store with no sales has no row, not zero");

  check(HOME_PATH === "/executive" && homeFor("executive") === "/executive", "Executives land on the Executive View");
  check(homeFor("super_admin") === "/admin/dashboard", "Super Admins land on the System Dashboard");
  check(!navFor("executive").some((n) => n.href === "/admin/dashboard"), "Executives don't see the System Dashboard");
  check(!navFor("super_admin").some((n) => n.href === "/executive"), "Super Admins don't see the Executive View (their portal starts at the System Dashboard)");
  check(navFor("super_admin")[0].href === homeFor("super_admin"), "first item in the Super Admin sidebar is their landing page");
  check(NAV[0].href === HOME_PATH && navFor("executive")[0].href === HOME_PATH, "Executive View is first in the Executive sidebar");
  check(NAV.every((n) => n.roles.every((r) => groupOf(n, r) !== "Workspace")), "every sidebar item has a group for each role that sees it");
  const execGroups = navGroupsFor("executive").map((g) => g.label);
  check(eq(execGroups, ["Overview", "Analysis"]), "executives see only business groups", JSON.stringify(execGroups));
  const adminGroups = navGroupsFor("super_admin").map((g) => g.label);
  check(eq(adminGroups, ["Overview", "Analysis", "Data sources", "Administration"]), "Super Admin sections run overview, analysis, data sources, administration", JSON.stringify(adminGroups));
  check(!NAV.some((n) => n.href === "/dashboard"), "the old shared Dashboard (a repeat of both home pages) is gone");
  check(!NAV.some((n) => n.href === "/governance"), "the Quality & Risk module is gone from the sidebar");
  check(!NAV.some((n) => n.href === "/data-integration"), "Data Integration is now tabs of the System Dashboard, not its own sidebar item");
  const labels = (role) => navFor(role).map((n) => n.label);
  check(
    eq(labels("executive"), ["Executive Dashboard", "Action Center", "Organizations", "BI Analytics", "OLAP Explorer"]),
    "Executive sidebar order",
    JSON.stringify(labels("executive")),
  );
  check(
    eq(labels("super_admin"), ["System Dashboard", "Action Center", "BI Analytics", "OLAP Explorer", "Organizations", "Users & Roles", "Activity Logs", "Settings"]),
    "Super Admin sidebar order",
    JSON.stringify(labels("super_admin")),
  );
  const seen = [];
  for (const n of NAV) if (seen[seen.length - 1] !== n.group) seen.push(n.group);
  check(seen.length === new Set(seen).size, "each group's items sit together, so each label shows once", JSON.stringify(seen));
}

// ======================================================== F: Super Admin System Dashboard (metadata only)
console.log("== F: System Dashboard");
{
  const at = (h) => hoursAgo(h);
  const batches = [
    { org_code: "A", entity: "order_lines", status: "succeeded", records_rejected: 0, finished_at: at(1) },
    { org_code: "A", entity: "order_lines", status: "partial", records_rejected: 3, finished_at: at(30) },
    { org_code: "B", entity: "order_lines", status: "failed", records_rejected: 0, finished_at: at(2) },
    { org_code: "B", entity: "order_lines", status: "running", records_rejected: 0, started_at: at(0.1) },
    { org_code: "B", entity: "products", status: "cancelled", records_rejected: 0, finished_at: at(3) },
    { org_code: "A", entity: "order_lines", status: "succeeded", records_rejected: 0, finished_at: at(24 * 20) },
  ];
  check(manilaDay("2026-12-18T17:00:00Z") === "2026-12-19", "run days use the Manila calendar");
  const r = runSummary(batches, { today: TODAY, days: 7 });
  check(r.succeeded === 1 && r.partial === 1 && r.failed === 1 && r.cancelled === 1 && r.inFlight === 1, "runs counted by outcome, running ones kept apart", JSON.stringify(r));
  check(near(r.successRate, 1 / 3), "success rate = succeeded / (succeeded + partial + failed); cancelled and running left out", String(r.successRate));
  check(r.rejected === 3, "rejected records summed over completed runs in the window");
  check(runSummary([], { today: TODAY }).successRate === null, "no runs means N/A, not 0% or 100%");
  const d = dailyRunOutcomes(batches, { today: TODAY, days: 14 });
  check(d.length === 14 && d[13].date === TODAY, "14 daily bars ending today");
  check(d.reduce((s, x) => s + x.total, 0) === 4, "daily bars hold completed runs only, inside the window");

  const view = buildAdminOverview(
    {
      organizations: [
        { org_key: 1, org_code: "A", org_name: "A store", is_active: true, registry_status: "approved" },
        { org_key: 2, org_code: "B", org_name: "B store", is_active: true, registry_status: "approved" },
        { org_key: 3, org_code: "P", org_name: "Pending", is_active: false, registry_status: "pending" },
      ],
      connections: [
        { org_code: "A", is_enabled: true, last_success_at: at(1) },
        { org_code: "B", is_enabled: true, last_success_at: at(8) },
      ],
      sourceSystems: [{ org_code: "A", is_active: true }, { org_code: "B", is_active: true }, { org_code: "P", is_active: false }],
      checkpoints: [
        { org_code: "A", entity: "order_lines", cursor_updated_at: at(1), last_success_at: at(1) },
        { org_code: "B", entity: "order_lines", cursor_updated_at: at(8), last_success_at: at(8) },
        { org_code: "B", entity: "products", cursor_updated_at: at(8), last_success_at: at(8) },
      ],
      batches,
      reconciliation: [{ org_code: "A", control_date: "2026-12-01", status: "mismatch" }],
      heldByOrg: { A: 5, B: 0, P: 0 },
    },
    { today: TODAY, now: NOW },
  );
  check(view.kpis.connected.value === 2 && view.kpis.connected.of === 3, "connected companies counted from enabled connections that have synced");
  check(view.kpis.activeSources === 2, "active sources counted apart from companies");
  check(view.kpis.breaches === 1, "one store past the 6-hour freshness limit");
  const B = view.stores.find((s) => s.org_code === "B");
  check(B.datasets.find((x) => x.entity === "order_lines").state === "failed", "a dataset whose latest run failed shows as failed");
  check(B.datasets.find((x) => x.entity === "products").state === "stale", "a dataset with an old success shows as stale");
  check(view.stores.find((s) => s.org_code === "P").state === "not_live", "pending store is not live, with no incidents");
  check(view.stores.find((s) => s.org_code === "A").state === "attention", "fresh datasets but held records and a mismatch: needs attention");
  check(view.incidents[0].severity === "high" && /B order lines: last sync failed/.test(view.incidents[0].text), "worst incident first", JSON.stringify(view.incidents));
  check(view.incidents.some((i) => /A: 1 day doesn't match/.test(i.text)) && view.incidents.some((i) => /A: 5 records held/.test(i.text)), "mismatches and held records become incidents");
  const hidden = buildAdminOverview({ organizations: [], connections: [], sourceSystems: null, checkpoints: [], batches: [], reconciliation: null, heldByOrg: null }, { today: TODAY, now: NOW });
  check(hidden.kpis.activeSources === null && hidden.kpis.runSuccess === null, "unreadable or empty sources show N/A, never zero");
}

// Fair comparisons and series that tell "no sales" from "no data" (data review, 19 Dec 2026).
{
  const b = execBounds("30d", "2026-12-19");
  const fair = comparability(["OLD", "NEW", "LATE"], b, {
    OLD: { first: "2024-01-03", last: "2026-12-18" },
    NEW: { first: "2026-12-01", last: "2026-12-18" },
    LATE: { first: "2026-09-01", last: "2026-11-29" },
  });
  check(fair.OLD.ok && !fair.NEW.ok && fair.NEW.reason === "new" && !fair.LATE.ok && fair.LATE.reason === "behind", "a store that started or stopped inside the two periods is not compared", JSON.stringify(fair));
  const rows = [
    { full_date: "2026-12-10", org_code: "LOW", orders: 1, net_sales_php: 500 },
    { full_date: "2026-12-12", org_code: "LOW", orders: 1, net_sales_php: 700 },
    { full_date: "2026-11-25", org_code: "BIG", orders: 90, net_sales_php: 400000 },
  ];
  const s = dailySeriesByOrg(rows, "2026-11-20", "2026-12-18", ["LOW", "BIG"], {
    LOW: { first: "2024-01-03", last: "2026-12-18" },
    BIG: { first: "2026-09-01", last: "2026-11-29" },
  });
  const low = s.series.find((x) => x.org_code === "LOW");
  const big = s.series.find((x) => x.org_code === "BIG");
  check(low.points[s.dates.indexOf("2026-12-11")] === 0, "a low-volume store's day without a sale is 0, not a gap");
  check(big.points[s.dates.indexOf("2026-11-28")] === 0 && big.points[s.dates.indexOf("2026-12-05")] === null, "after a store's newest sales day the chart shows no data, not a fall to zero");
  check(big.through === "2026-11-29" && low.through === null && low.total === 1200 && big.max === 400000, "series carry their total, peak and where the data stops");
  const legacy = dailySeriesByOrg(rows, "2026-12-09", "2026-12-12", ["LOW"]);
  check(legacy.series[0].points[2] === null, "without coverage, missing days stay unknown");
  check(shortDay("2026-11-29", 2026) === "29 Nov" && shortDay("2023-12-15", 2026) === "15 Dec 2023", "dates in sentences read as 29 Nov, with the year only when it differs");
}

// Business views: month vs target, trend average, stock risks and the attention list.
{
  const rows = [
    { org_code: "A", full_date: "2026-12-01", net_sales_php: 100 },
    { org_code: "A", full_date: "2026-12-18", net_sales_php: 100 },
    { org_code: "A", full_date: "2026-12-19", net_sales_php: 999 },
    { org_code: "B", full_date: "2026-11-29", net_sales_php: 50 },
  ];
  const t = [
    { org_code: "A", year_month: "2026-12", metric: "net_sales", target_amount_php: 310 },
    { org_code: "B", year_month: "2026-12", metric: "net_sales", target_amount_php: 500 },
    { org_code: "B", year_month: "2026-11", metric: "net_sales", target_amount_php: 500 },
  ];
  const m = monthToDate(rows, t, "2026-12-19", { A: "2026-12-18", B: "2026-11-29" });
  const A = m.find((x) => x.org_code === "A");
  const B = m.find((x) => x.org_code === "B");
  check(m.length === 2 && A.actual === 200, "month to date counts complete days only (today left out)", JSON.stringify(A));
  check(near(A.projected, (200 / 18) * 31) && A.state === "on_track", "projection is the daily pace times the days in the month");
  check(B.state === "no_data" && B.through === "2026-11-29" && B.projected === null, "a store with no data this month says so instead of 0%");
  const ma = movingAverage([10, 20, 30, 40, null], 3);
  check(ma[0] === null && ma[2] === 20 && ma[3] === 30 && ma[4] === null, "7-day style average starts once there are enough days and never fills a gap", JSON.stringify(ma));
  const risks = stockRisks([
    { org_code: "A", product_name: "Top", stock_status: "Out of stock", units_sold_30d: 900, quantity_on_hand: 0, inventory_value_php: 0 },
    { org_code: "A", product_name: "Idle", stock_status: "In stock", units_sold_30d: 0, quantity_on_hand: 5, inventory_value_php: 800 },
    { org_code: "A", product_name: "Seller", stock_status: "In stock", units_sold_30d: 3, quantity_on_hand: 5, inventory_value_php: 200 },
  ]);
  check(risks.outSellers.length === 1 && near(risks.idleShare, 0.8), "stock risks: selling products out of stock and value not sold in 30 days");
  const items = attentionItems({
    health: [{ org_code: "B", state: "attention", reasons: ["No sales data after 29 Nov."] }],
    mtd: [{ org_code: "A", state: "behind", projectedAttainment: 0.8 }],
    risks,
    names: { A: "Store A", B: "Store B" },
  });
  check(items[0].level === "high" && /Store B: No sales data after 29 Nov, so its recent sales are missing/.test(items[0].text), "a data gap comes first, in plain words", JSON.stringify(items));
  check(items.some((i) => /Store A is heading for 80%/.test(i.text)) && items.some((i) => /Top \(Store A, 900 sold/.test(i.text)) && items.some((i) => /80% of its stock value/.test(i.text)), "targets behind pace, out-of-stock best sellers and idle stock are listed");
}

// Monthly target bars on BI Analytics and Organizations count net sales after returns, so they match the Executive
// Dashboard's month vs target for the same store and month.
{
  const raw = [
    { org_code: "Z", full_date: "2026-11-30", net_sales_php: 80, refund_php: 0, net_sales_after_returns_php: 80 },
    { org_code: "Z", full_date: "2026-12-01", net_sales_php: 500, refund_php: 180, net_sales_after_returns_php: 320 },
    { org_code: "Z", full_date: "2026-12-18", net_sales_php: 300, refund_php: 0, net_sales_after_returns_php: 300 },
    { org_code: "Z", full_date: "2026-12-19", net_sales_php: 999, refund_php: 0, net_sales_after_returns_php: 999 },
  ];
  const view = [
    { org_code: "Z", year_month: "2026-12", metric: "net_sales", target_amount_php: 1000, actual: 1799 },
    { org_code: "Z", year_month: "2026-11", metric: "net_sales", target_amount_php: 100, actual: 80 },
    { org_code: "Z", year_month: "2026-10", metric: "net_sales", target_amount_php: 100, actual: 50 },
    { org_code: "Z", year_month: "2026-12", metric: "gross_profit", target_amount_php: 10, actual: 7 },
  ];
  const fixed = targetsAfterReturns(view, raw, "2026-12-19");
  const dec = fixed.find((t) => t.year_month === "2026-12" && t.metric === "net_sales");
  check(dec.actual === 620 && dec.actual_before_returns === 1799, "a target bar counts sales after returns, complete days only", JSON.stringify(dec));
  const mtd = monthToDate(recognizedRows(raw).rows, view, "2026-12-19", { Z: "2026-12-18" }).find((x) => x.org_code === "Z");
  check(mtd.actual === dec.actual && mtd.attainmentSoFar === dec.actual / dec.target_amount_php, "the target bar and the Executive Dashboard show the same attainment", JSON.stringify(mtd));
  check(fixed.find((t) => t.year_month === "2026-11").actual === 80, "a past month counts all its days");
  check(fixed.find((t) => t.year_month === "2026-10").actual === null, "a month with no daily rows reads as no data, never the view's before-returns figure");
  check(fixed.find((t) => t.metric === "gross_profit").actual === 7, "other target metrics are left alone");
  const old = targetsAfterReturns(view, [{ org_code: "Z", full_date: "2026-12-01", net_sales_php: 500 }], "2026-12-19");
  check(old === view, "without an after-returns column (older database, demo) the targets are left as they are");
  check(monthStartBack("2026-12-19", 1) === "2026-11-01" && monthStartBack("2026-01-05", 2) === "2025-11-01", "month starts count back across a year");
}

// BI "Organization comparison" trend: one panel per organization; after its newest day with orders the line stops
// (a gap marked "no data synced"), never a fall to zero.
{
  const rows = [
    { org_code: "K", full_date: "2026-11-28", orders: 200 },
    { org_code: "K", full_date: "2026-11-29", orders: 180 },
    { org_code: "K", full_date: "2026-11-30", orders: 0 },
    { org_code: "Z", full_date: "2026-11-28", orders: 5, gross_profit_php: null },
    { org_code: "Z", full_date: "2026-11-30", orders: 3, gross_profit_php: 40 },
  ];
  const { dates, panels } = comparisonPanels(rows, ["K", "Z", "P"], "2026-11-28", "2026-12-01", "orders");
  const [K, Z, P] = panels;
  check(dates.length === 4 && panels.map((p) => p.org_code).join() === "K,Z,P", "one panel per organization, in the order given, over every day");
  check(K.points.join() === "200,180,," && K.through === "2026-11-29", "after the newest day with orders the line has a gap, not zero", JSON.stringify(K));
  check(Z.points.join() === "5,0,3," && Z.through === "2026-11-30", "a day with no row inside the synced days is a day with no sales (0)", JSON.stringify(Z));
  check(P.empty && P.points.every((v) => v == null), "an organization with no orders in the period is all gap");
  const gp = comparisonPanels(rows, ["Z"], "2026-11-28", "2026-11-30", "gross_profit_php").panels[0];
  check(gp.points[0] === null && gp.points[1] === 0 && gp.points[2] === 40 && gp.through === null, "a null value (no product costs) stays a gap", JSON.stringify(gp));
}

// Total sales and revenue (the professor's two figures): total sales is gross sales; revenue is net sales plus the
// shipping fees charged, without the sales tax collected.
{
  const k = summarizeDailyKpis([
    { gross_php: 1000, discount_php: 100, net_sales_php: 900, tax_php: 108, shipping_php: 50, total_php: 1058, orders: 3 },
    { gross_php: 500, discount_php: 0, net_sales_php: 450, tax_php: 54, shipping_php: 0, total_php: 554, orders: 1 },
  ]);
  check(k.gross_php === 1500, "total sales is the sum of gross sales, before discounts and returns", JSON.stringify(k));
  check(k.revenue_php === 1400 && k.revenue_php === k.net_sales_php + k.shipping_php, "revenue is net sales plus shipping fees, without tax");
  check(k.revenue_php !== k.net_sales_php && k.revenue_php < k.total_php, "revenue differs from net sales and from the total collected");
}

// The KPI Dictionary page was removed (Dec 2026): not in any sidebar; its old address redirects.
{
  check(!NAV.some((n) => n.href === "/kpi-dictionary" || /dictionary/i.test(n.label)), "the KPI Dictionary is not in the sidebar");
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
