// Tests for the OLAP Explorer screen's logic (lib/olap.js) and its demo engine (lib/olapDemo.js).
//
//   node scripts/test_olap_explorer.mjs            # part A only: screen logic, no database
//   node scripts/test_olap_explorer.mjs --pg       # part A + part B against a DISPOSABLE local PostgreSQL
//
// Part B builds a throwaway database from every migration (as scripts/run_local_tests.sh does), replaces the source
// view of api.olap with a table holding the demo lines, and checks that the REAL api.olap and the browser demo engine
// return the same rows for the same requests, including the requests the screen itself builds (drill-down, pivot,
// filter values). Connection: PGHOST/PGPORT/PGUSER/PGPASSWORD. Never point it at a real project.
// In that throwaway database app.is_active() is replaced by "true": this part tests arithmetic, not access
// (access to api.olap is covered by supabase/tests/m5_reporting.sql).

import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import * as O from "../lib/olap.js";
import { generateDemoLines, runDemoOlap } from "../lib/olapDemo.js";
import { REPORTS, addChannelShare, lastFullQuarter } from "../lib/olapReports.js";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
let pass = 0;
let fail = 0;
function check(ok, name, detail = "") {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${!ok && detail ? `\n      ${detail}` : ""}`);
}
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);

// ============================================================== part A: screen logic
console.log("== Part A: screen logic (lib/olap.js)");

const base = {
  dimensions: ["organization", "month"],
  measures: ["net_sales", "orders"],
  mode: "group",
  dateFrom: "2026-01-01",
  dateTo: "2026-12-31",
  filters: {},
  limit: 1000,
};

// pickers offer exactly the names api.olap allows (migration 28)
const mig = readdirSync(join(ROOT, "supabase/migrations")).find((f) => f.includes("reporting_olap_and_access"));
const sql = execFileSync("cat", [join(ROOT, "supabase/migrations", mig)]).toString();
const dimList = sql.match(/c_dims constant text\[\] := array\[([^\]]+)\]/s)[1].match(/'([a-z_]+)'/g).map((s) => s.slice(1, -1));
const measBlock = sql.match(/c_measures constant jsonb := jsonb_build_object\((.*?)\);\n/s)[1];
const measList = [...measBlock.matchAll(/^\s+'([a-z_]+)',\s*'/gm)].map((m) => m[1]);
check(eq(O.DIMENSIONS.map((d) => d.key), dimList), "dimension picker = api.olap allow-list (16 names, same order)", JSON.stringify(dimList));
check(eq(O.MEASURES.map((m) => m.key).sort(), [...measList].sort()) && measList.length === 14, "measure picker = api.olap allow-list (14 names)", JSON.stringify(measList));
check(O.HIERARCHIES.flat().every(O.isDimension), "every hierarchy level is an allow-listed dimension");

// request building
const req = O.buildRequest({ ...base, filters: { channel: ["Online"], city: [] } });
check(eq(req.p_filters, { channel: ["Online"] }), "an empty filter list is never sent (5.2)");
check(eq(req.p_measures, ["net_sales", "orders"]), "measures sent as picked");
check(eq(O.buildRequest({ ...base, measures: ["gross_profit"] }).p_measures, ["gross_profit", "cost_coverage_pct"]), "a cost measure brings cost coverage with it (A1)");
check(eq(O.buildRequest({ ...base, measures: ["cogs", "cost_coverage_pct"] }).p_measures, ["cogs", "cost_coverage_pct"]), "coverage not duplicated");
check(O.validateState(base).length === 0, "a valid state has no problems");
check(O.validateState({ ...base, measures: [] }).length === 1, "no measure is refused before the round trip");
check(O.validateState({ ...base, dimensions: ["year", "quarter", "month", "day", "city", "brand", "product"] }).some((p) => p.includes("6")), "7 dimensions refused");
check(O.validateState({ ...base, dateFrom: "2026-12-31", dateTo: "2026-01-01" }).length === 1, "reversed dates refused");
check(O.validateState({ ...base, dateFrom: "2020-01-01", dateTo: "2026-01-06" }).length === 1, "over 1,830 days refused");
check(O.validateState({ ...base, dateFrom: "2026-02-30x" }).length === 1, "malformed date refused");

// cascading filters (5.2): a parent change resets its children; None means do not filter
let f = O.setFilter({}, "region", ["Western Visayas"]);
f = O.setFilter(f, "province", ["Negros Occidental"]);
f = O.setFilter(f, "city", ["Bacolod City"]);
f = O.setFilter(f, "channel", ["Online"]);
const f2 = O.setFilter(f, "region", ["NCR"]);
check(eq(f2, { region: ["NCR"], channel: ["Online"] }), "changing the region resets province and city, keeps channel");
check(eq(O.setFilter(f, "region", ["Western Visayas"]), f), "re-setting the same region keeps its children");
check(eq(O.setFilter(f2, "region", []), { channel: ["Online"] }), "clearing a filter removes it");

// drill-down and roll-up (FR-21, FR-22, 18.7)
const d1 = O.drillDown({ ...base, dimensions: ["organization", "year"] }, "year", "2026");
check(eq(d1.dimensions, ["organization", "quarter"]) && eq(d1.filters, { year: ["2026"] }), "drill year 2026 -> quarters of 2026");
const d2 = O.drillDown(d1, "quarter", "2026-Q4");
check(eq(d2.dimensions, ["organization", "month"]) && eq(d2.filters, { year: ["2026"], quarter: ["2026-Q4"] }), "drill Q4 -> months, both filters kept");
check(O.drillDown(d2, "organization", "PSG") === null, "organization has no finer level in its own hierarchy");
check(O.drillDown({ ...base, dimensions: ["day"] }, "day", "2026-01-01") === null, "day is the finest time level");
check(O.drillDown({ ...base, dimensions: ["category"] }, "category", null) === null, "a blank value cannot be drilled");
const d3 = O.drillDown({ ...base, dimensions: ["category", "subcategory"] }, "category", "Albums");
check(eq(d3.dimensions, ["subcategory"]), "drilling into a level already shown does not duplicate it");
check(eq(O.drillFromCompany({ ...base, dimensions: ["month"] }).dimensions, ["organization", "month"]), "company -> organization adds the organization dimension");
const r1 = O.rollUp(d2, "month");
check(eq(r1.dimensions, ["organization", "quarter"]) && !("month" in r1.filters), "roll month up to quarter");
const r2 = O.rollUp({ ...base, dimensions: ["organization", "month"], filters: { organization: ["PSG"] } }, "organization");
check(eq(r2.dimensions, ["month"]) && eq(r2.filters, {}), "organization rolls up to the company");
check(O.rollUp({ ...base, dimensions: ["brand"] }, "brand") === null && !O.canRollUp("brand"), "brand has no parent level");
check(O.nextLevel("region") === "province" && O.parentLevel("platform") === "channel", "location and channel hierarchies");

// values request for the filter picker
const vr = O.buildValuesRequest({ ...base, filters: { region: ["NCR"], province: ["Metro Manila"], channel: ["Online"] } }, "province");
check(eq(vr.p_dimensions, ["province"]) && eq(vr.p_filters, { region: ["NCR"], channel: ["Online"] }) && vr.p_limit === 200, "province values cascade from region, ignore own and finer filters");

// subtotal labelling (FR-26): GROUPING() decides, not the NULL
const rows = [
  { organization: "PSG", channel: null, organization_is_total: false, channel_is_total: false, net_sales: 5 },
  { organization: "PSG", channel: null, organization_is_total: false, channel_is_total: true, net_sales: 9 },
  { organization: null, channel: null, organization_is_total: true, channel_is_total: true, net_sales: 20 },
];
check(O.cellText(rows[0], "channel", "rollup") === "(blank)", "a real NULL reads (blank)");
check(O.cellText(rows[1], "channel", "rollup") === "All channel type", "a subtotal reads All ...");
check(!O.isSubtotalRow(rows[0], ["organization", "channel"], "rollup") && O.isSubtotalRow(rows[1], ["organization", "channel"], "rollup"), "subtotal rows recognised by flag");
check(O.isGrandTotalRow(rows[2], ["organization", "channel"], "rollup") && !O.isGrandTotalRow(rows[1], ["organization", "channel"], "rollup"), "grand total recognised");
check(O.cellText({ channel: null }, "channel", "group") === "(blank)", "group mode never shows a subtotal");

// formatting: blank is never zero (21.6, A1)
check(O.formatMeasure("gross_profit", null) === "Not tracked", "missing cost reads Not tracked");
check(O.formatMeasure("avg_order_value", null) === "–", "missing non-cost value reads –");
check(O.formatMeasure("gross_margin_pct", 41.5) === "41.50%" && O.formatMeasure("cost_coverage_pct", 54) === "54.0%", "percentages as the database computed them");
check(O.formatMeasure("orders", 1234) === "1,234", "counts");
check(O.formatMeasure("net_sales", 0) !== "–" && O.formatMeasure("net_sales", 0).includes("0.00"), "a real zero is shown as zero");

// pivot from a cube result
const cubeRows = [
  ["PSG", false, "Online", false, 10], ["PSG", false, "Walk-in", false, 5], ["PSG", false, null, true, 15],
  ["KPOP", false, "Online", false, 7], ["KPOP", false, null, true, 7],
  [null, true, "Online", false, 17], [null, true, "Walk-in", false, 5], [null, true, null, true, 22],
].map(([o, ot, c, ct, v]) => ({ organization: o, organization_is_total: ot, channel: c, channel_is_total: ct, net_sales: v }));
const pv = O.buildPivot({ rows: cubeRows }, ["organization"], "channel", "net_sales");
check(eq(pv.columns.map((c) => c.label), ["Online", "Walk-in", "Total"]), "pivot columns + Total");
check(eq(pv.rows.map((r) => r.labels[0].kind === "total" ? "ALL" : r.labels[0].value), ["KPOP", "PSG", "ALL"]), "pivot rows sorted, grand total last");
check(pv.rows[0].cells[JSON.stringify("Walk-in")] === undefined && pv.rows[2].cells.__total__ === 22, "missing cell stays empty; grand total from the database");
const pv2 = O.buildPivot({ rows: cubeRows }, ["channel"], "organization", "net_sales");
check(eq(pv2.columns.map((c) => c.label), ["KPOP", "PSG", "Total"]) && pv2.rows.find((r) => r.labels[0].value === "Online").cells.__total__ === 17, "swapping rows and columns uses the same database totals");

// CSV
const csv = O.toCsv(["a", "b"], [["=cmd()", 1], ["x,y", null], ['say "hi"', -3]]);
check(csv === "a,b\r\n'=cmd(),1\r\n\"x,y\",\r\n\"say \"\"hi\"\"\",-3\r\n", "CSV quoting, formula guard on text, numbers untouched", JSON.stringify(csv));
check(O.toCsv(["a"], Array.from({ length: 20005 }, () => [1])).split("\r\n").length - 2 === 20000, "CSV capped at 20,000 rows");
const tcsv = O.tableCsv({ rows: rows }, ["organization", "channel"], "rollup", ["net_sales"]);
check(tcsv.includes("PSG,(blank),5") && tcsv.includes("PSG,All channel type,9") && tcsv.includes("All organization,All channel type,20"), "table CSV keeps blank and subtotal labels apart");

// errors
check(O.explainError({ code: "PGRST202", message: "Could not find the function api.olap" }).kind === "missing", "missing function explained");
check(O.explainError({ code: "PT400", message: "UNKNOWN_MEASURE" }).text.includes("measures"), "PT400 codes explained");

// dates
check(O.manilaToday(new Date("2026-12-13T17:30:00Z")) === "2026-12-14", "today is Manila's date");
check(O.addDays("2026-03-01", -1) === "2026-02-28" && O.daysBetween("2026-01-01", "2026-12-31") === 364, "date arithmetic");

// demo engine sanity without a database
const demo = generateDemoLines({ endDate: "2026-12-13" });
check(demo.length > 20000, `demo dataset generated (${demo.length} lines)`);
check(eq(generateDemoLines({ endDate: "2026-12-13" }).slice(0, 50), demo.slice(0, 50)), "demo dataset is reproducible");
check(demo.every((r) => r.organization !== "KPOP" || r.unit_cost == null), "demo KpopHAVEN lines carry no cost (A1)");
let err = "";
try { runDemoOlap(demo, { ...O.buildRequest(base), p_measures: ["net_sales); drop table x; --"] }); } catch (e) { err = e.message; }
check(err === "UNKNOWN_MEASURE", "demo engine refuses unknown names like api.olap");
const g = runDemoOlap(demo, { ...O.buildRequest({ ...base, dimensions: ["organization", "channel"], mode: "rollup", dateFrom: "2025-12-14", dateTo: "2026-12-13" }) });
const grand = g.rows.find((r) => r.organization_is_total && r.channel_is_total).net_sales;
const sumOrg = g.rows.filter((r) => !r.organization_is_total && r.channel_is_total).reduce((a, r) => a + r.net_sales, 0);
check(Math.abs(grand - sumOrg) < 0.005, "demo roll-up: organization subtotals add up to the grand total");

// ready-made reports (4.5.1, FR-29)
check(eq(lastFullQuarter("2026-12-14"), { from: "2026-07-01", to: "2026-09-30" }), "last full quarter in Q4 is Q3");
check(eq(lastFullQuarter("2026-02-10"), { from: "2025-10-01", to: "2025-12-31" }), "last full quarter in Q1 is last year's Q4");
check(REPORTS.length === 9, "the report catalog has the 9 reports of 4.5.1");
const rDates = { dateFrom: "2025-12-14", dateTo: "2026-12-13", filters: {}, limit: 1000 };
for (const r of REPORTS.filter((x) => !x.unavailable)) {
  const st = { ...rDates, ...r.state };
  const problems = O.validateState(st);
  let out = null;
  let e2 = "";
  try {
    if (r.pivot) {
      const rowDims = st.dimensions.filter((d) => d !== r.pivot.colDim);
      out = O.buildPivot(runDemoOlap(demo, O.buildPivotRequest(st, rowDims, r.pivot.colDim)), rowDims, r.pivot.colDim, r.pivot.measure);
    } else out = runDemoOlap(demo, O.buildRequest(st));
  } catch (ex) { e2 = ex.message; }
  check(problems.length === 0 && !e2 && (out.rows || []).length > 0, `report runs on demo data: ${r.name}`, problems.join("; ") || e2);
}
const shareRep = REPORTS.find((r) => r.share);
const shared = addChannelShare(runDemoOlap(demo, O.buildRequest({ ...rDates, ...shareRep.state })));
const groups = new Map();
for (const r of shared.rows.filter((x) => !x.channel_is_total && !x.month_is_total)) {
  const k = `${r.organization}|${r.month}`;
  groups.set(k, (groups.get(k) || 0) + (r.share_net_sales ?? 0));
}
check(groups.size > 0 && [...groups.values()].every((v) => Math.abs(v - 100) <= 0.5), "channel shares add up to 100% per organization and month");
check(shared.rows.filter((x) => x.channel_is_total).every((x) => x.share_net_sales == null), "subtotal rows get no share");

// ============================================================== part B: demo engine vs the real api.olap
if (process.argv.includes("--pg")) {
  console.log("\n== Part B: browser demo engine vs real api.olap on a disposable PostgreSQL");
  const DB = "omnispace_olap_explorer_test";
  const psql = (args, input) => execFileSync("psql", ["-v", "ON_ERROR_STOP=1", "-q", "-X", ...args], { input, maxBuffer: 1 << 28, stdio: ["pipe", "pipe", "pipe"] }).toString();
  psql(["-d", "postgres", "-c", `drop database if exists ${DB}`, "-c", `create database ${DB}`]);
  psql(["-d", DB, "-f", join(ROOT, "supabase/tests/local_stubs.sql")]);
  for (const m of readdirSync(join(ROOT, "supabase/migrations")).filter((x) => x.endsWith(".sql")).sort()) {
    psql(["-d", DB, "-f", join(ROOT, "supabase/migrations", m)]);
  }
  const lines = generateDemoLines({ endDate: "2026-12-13" });
  const dir = mkdtempSync(join(tmpdir(), "olap-"));
  const csvPath = join(dir, "lines.csv");
  const cols = ["organization", "department", "category", "subcategory", "brand", "product", "channel", "platform", "year", "quarter",
    "month", "day", "region", "province", "city", "payment_method", "full_date", "source_order_id", "quantity"];
  const money = ["unit_cost", "gross", "discount", "net", "tax", "shipping", "total", "cogs", "gross_profit"];
  writeFileSync(csvPath, lines.map((r) => [...cols.map((c) => r[c]), ...money.map((c) => (r[c] == null ? "" : (r[c] / 100).toFixed(2)))]
    .map((v) => `"${String(v).replace(/"/g, '""')}"`).join(",").replace(/""(,|$)/g, "$1")).join("\n") + "\n");
  psql(["-d", DB], `
    create or replace function app.is_active() returns boolean language sql stable as $$ select true $$; -- THROWAWAY DB ONLY
    drop view reporting.v_olap_sales cascade;
    create table reporting.v_olap_sales (
      organization text, department text, category text, subcategory text, brand text, product text, channel text,
      platform text, year text, quarter text, month text, day text, region text, province text, city text,
      payment_method text, full_date date, source_order_id text, quantity int, unit_cost numeric(14,2),
      gross_php numeric(14,2), discount_php numeric(14,2), net_sales_php numeric(14,2), tax_php numeric(14,2),
      shipping_php numeric(14,2), total_php numeric(14,2), cogs_php numeric(14,2), gross_profit_php numeric(14,2));
    \\copy reporting.v_olap_sales from '${csvPath}' with (format csv)
  `);
  const loaded = psql(["-d", DB, "-At", "-c", "select count(*) from reporting.v_olap_sales"]).trim();
  check(Number(loaded) === lines.length, `the same ${lines.length} demo lines loaded into the database`);

  const real = (r) => {
    const q = `select api.olap(${lit(`{${r.p_dimensions.join(",")}}`)}::text[], ${lit(`{${r.p_measures.join(",")}}`)}::text[], ${lit(r.p_mode)}, ${lit(r.p_date_from)}::date, ${lit(r.p_date_to)}::date, ${lit(JSON.stringify(r.p_filters))}::jsonb, ${r.p_limit})::text`;
    try {
      return JSON.parse(psql(["-d", DB, "-At", "-c", q]));
    } catch (e) {
      const m = String(e.stderr || e.message).match(/ERROR:\s+([A-Z_]+)/);
      return { error: m ? m[1] : String(e.stderr || e.message) };
    }
  };
  const lit = (s) => `'${String(s).replace(/'/g, "''")}'`;
  const demoRun = (r) => {
    try {
      return runDemoOlap(lines, r);
    } catch (e) {
      return { error: e.message };
    }
  };
  const canon = (rows, measures) =>
    rows.map((row) => JSON.stringify(Object.keys(row).sort().map((k) => [k, measures.includes(k) && row[k] != null ? Number(row[k]) : row[k]]))).sort();
  function same(name, r) {
    const a = real(r);
    const b = demoRun(r);
    if (a.error || b.error) return check(a.error === b.error, `${name}: same refusal (${a.error})`, `real=${a.error} demo=${b.error}`);
    const ca = canon(a.rows, r.p_measures);
    const cb = canon(b.rows, r.p_measures);
    let diff = "";
    if (ca.length !== cb.length) diff = `row count real=${ca.length} demo=${cb.length}`;
    else {
      for (let i = 0; i < ca.length && !diff; i += 1) {
        const x = JSON.parse(ca[i]);
        const y = JSON.parse(cb[i]);
        for (let j = 0; j < x.length; j += 1) {
          const [k, va] = x[j];
          const vb = y[j]?.[1];
          const tol = typeof va === "number" && typeof vb === "number" ? Math.abs(va - vb) <= 0.0051 : va === vb;
          if (y[j]?.[0] !== k || !tol) {
            diff = `row ${i} ${k}: real=${va} demo=${vb}`;
            break;
          }
        }
      }
    }
    check(!diff && a.truncated === b.truncated && a.row_count === b.row_count, `${name}: ${ca.length} rows identical`, diff || `truncated ${a.truncated}/${b.truncated}`);
  }

  const S = { ...base, dateFrom: "2025-12-14", dateTo: "2026-12-13", limit: 5000 };
  const ALL = O.MEASURES.map((m) => m.key);
  same("company total, every measure", O.buildRequest({ ...S, dimensions: [], measures: ALL }));
  same("group organization x month, every measure", O.buildRequest({ ...S, dimensions: ["organization", "month"], measures: ALL }));
  same("roll-up organization > category > product (report: drill-down)", O.buildRequest({ ...S, dimensions: ["organization", "category", "product"], measures: ["net_sales", "units"], mode: "rollup" }));
  same("roll-up organization x month (report: net sales by org by month)", O.buildRequest({ ...S, dimensions: ["organization", "month"], measures: ["net_sales"], mode: "rollup" }));
  same("cube organization x channel (report: all subtotal combinations)", O.buildRequest({ ...S, dimensions: ["organization", "channel"], measures: ["orders", "net_sales"], mode: "cube" }));
  same("slice channel = Online", O.buildRequest({ ...S, dimensions: ["organization"], measures: ["net_sales", "orders"], filters: { channel: ["Online"] } }));
  same("dice 2 orgs x 3 categories x last quarter, margin", O.buildRequest({ ...S, dateFrom: "2026-09-01", dateTo: "2026-11-30", dimensions: ["organization", "category"], measures: ["net_sales", "gross_margin_pct"], filters: { organization: ["PSG", "ZPU"], category: ["Footwear", "Equipment", "Laptops"] } }));
  same("pivot request: cube region x channel x quarter", O.buildPivotRequest({ ...S, measures: ["net_sales"] }, ["region", "channel"], "quarter"));
  same("KpopHAVEN cost measures stay empty, coverage 0 (A1)", O.buildRequest({ ...S, dimensions: ["organization", "brand"], measures: ["cogs", "gross_profit", "gross_margin_pct"], filters: { organization: ["KPOP"] }, mode: "rollup" }));
  same("partial cost coverage per product (PSG)", O.buildRequest({ ...S, dimensions: ["product"], measures: ["gross_profit", "gross_margin_pct", "cost_coverage_pct"], filters: { organization: ["PSG"] } }));
  same("drill-down path built by the screen", O.buildRequest(O.drillDown(O.drillDown({ ...S, dimensions: ["year"], measures: ["net_sales", "avg_order_value"] }, "year", "2026"), "quarter", "2026-Q3")));
  same("filter values request (province, cascading)", O.buildValuesRequest({ ...S, filters: { region: ["Western Visayas"], city: ["Bacolod City"] } }, "province"));
  same("empty result: unknown value", O.buildRequest({ ...S, filters: { organization: ["NOPE"] } }));
  same("empty input with roll-up (grand total row on no data)", O.buildRequest({ ...S, dimensions: ["organization"], mode: "rollup", filters: { organization: ["NOPE"] } }));
  same("empty input, no dimensions", O.buildRequest({ ...S, dimensions: [], filters: { organization: ["NOPE"] } }));
  same("truncation at the limit (day x organization, limit 50)", O.buildRequest({ ...S, dimensions: ["day", "organization"], measures: ["net_sales"], limit: 50 }));
  same("cube of three dimensions, every measure", O.buildRequest({ ...S, dimensions: ["organization", "channel", "payment_method"], measures: ALL, mode: "cube" }));
  same("refusal: unknown measure", { ...O.buildRequest(S), p_measures: ["net_sales) from x; --"] });
  same("refusal: unknown filter dimension", { ...O.buildRequest(S), p_filters: { "1=1 --": ["x"] } });
  same("refusal: too many dimensions", { ...O.buildRequest(S), p_dimensions: ["year", "quarter", "month", "day", "city", "brand", "product"] });
  same("refusal: empty filter list", { ...O.buildRequest(S), p_filters: { channel: [] } });
  same("refusal: bad mode", { ...O.buildRequest(S), p_mode: "pivot" });
  psql(["-d", "postgres", "-c", `drop database if exists ${DB}`]);
}

console.log(`\n${fail === 0 ? "ALL PASSED" : "FAILURES"}: ${pass} passed, ${fail} failed`);
process.exit(fail === 0 ? 0 : 1);
