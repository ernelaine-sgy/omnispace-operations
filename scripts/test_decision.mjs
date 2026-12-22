// Decision support screen logic (lib/decision.js) and chart options (lib/chartOptions.js), with plain Node.
// Run: node scripts/test_decision.mjs   (exit 1 on any failure)
import {
  ACTION_MOVES,
  bridgeHeadline,
  bridgeReconciles,
  canMove,
  defaultDue,
  dueLabel,
  filterInsights,
  groupActions,
  insightCounts,
  outcomeVerdict,
  priorPeriod,
  recognizedRows,
  safeLink,
  sortInsights,
  suggestedActionTitle,
  unreadCount,
  waterfallRows,
} from "../lib/decision.js";
import { contributionOption, waterfallAxisMin, waterfallOption, waterfallSummary } from "../lib/chartOptions.js";

let pass = 0;
const fails = [];
const check = (ok, msg) => (ok ? pass++ : fails.push(msg));
const money = (v) => `P${Math.round(v)}`;

// The bridge from the database test fixture (supabase/tests/m40_decision.sql): 2500 -> 920.
const bridge = {
  opening_gross_profit: 2500,
  closing_gross_profit: 920,
  change: -1580,
  group_by: "category",
  steps: [
    { key: "volume", label: "Volume", amount: -1375 },
    { key: "price_mix", label: "Price and product mix", amount: 100 },
    { key: "cost", label: "Unit cost", amount: -125 },
    { key: "discounts", label: "Discounts", amount: -100 },
    { key: "returns", label: "Returns", amount: -80 },
  ],
  groups: [
    { group: "Footwear", change: -1280, prior_margin_pct: 40, current_margin_pct: 37.5 },
    { group: "Balls", change: -300, prior_margin_pct: 50, current_margin_pct: 50 },
  ],
};

// waterfall
const rows = waterfallRows(bridge);
check(rows.length === 7 && rows[0].key === "opening" && rows[6].key === "closing", "waterfall: opening, 5 steps, closing");
check(rows[1].start === 2500 && rows[1].end === 1125 && rows[1].base === 1125 && rows[1].value === 1375 && rows[1].kind === "down", "volume bar floats from 1125 to 2500");
check(rows[2].start === 1125 && rows[2].end === 1225 && rows[2].base === 1125 && rows[2].value === 100 && rows[2].kind === "up", "price bar floats from 1125 to 1225");
check(rows[5].end === 920 && rows[6].base === 0 && rows[6].value === 920, "the last step lands on the closing total");
check(bridgeReconciles(bridge), "steps reconcile to the change");
check(!bridgeReconciles({ ...bridge, closing_gross_profit: 921 }), "a one-peso gap is caught");
check(bridgeReconciles({ ...bridge, steps: bridge.steps.map((s) => ({ ...s, amount: s.amount + 0.001 })) }) === true, "sub-cent float noise does not fail reconciliation");
const head = bridgeHeadline(bridge, money);
check(/fell by P1580/.test(head) && /volume/.test(head) && /Footwear/.test(head), "headline names the fall, the biggest driver and the group");
check(bridgeHeadline({ ...bridge, change: 0, steps: bridge.steps.map((s) => ({ ...s, amount: 0 })) }, money) === "Gross profit did not change.", "flat headline");
check(waterfallRows(null).length === 0, "no bridge, no rows");

// negative totals: a loss-making period still draws
const loss = waterfallRows({ opening_gross_profit: 100, closing_gross_profit: -50, steps: [{ key: "returns", label: "Returns", amount: -150 }] });
check(loss[1].base === -50 && loss[1].value === 150 && loss[2].base === -50 && loss[2].value === 50, "a fall below zero draws from the negative side");

// chart options
const opt = waterfallOption(rows, { money });
check(opt.series.length === 2 && opt.series[0].itemStyle.color === "transparent", "waterfall: invisible base series + visible series");
check(opt.series[1].data.map((d) => d.value).join() === rows.map((r) => r.value).join(), "waterfall values come from the rows");
check(opt.series[1].data[1].itemStyle.color !== opt.series[1].data[2].itemStyle.color, "falls and rises have different colours");
check(opt.aria.enabled === true, "chart has an accessible description");
check(opt.yAxis.min === 0, "value axis starts at zero when nothing is negative");
check(waterfallOption(loss, { money }).yAxis.min === undefined, "value axis opens below zero for a loss");
const big = waterfallRows({ opening_gross_profit: 5512340, closing_gross_profit: 5797805, steps: [{ key: "volume", label: "Volume", amount: 412300 }, { key: "returns", label: "Returns", amount: -126835 }] });
const zm = waterfallAxisMin(big);
check(zm != null && zm > 0 && zm < 5512340 && zm % 10000 === 0, "small steps on large totals: the axis starts at a round value above zero");
check(/not zero/.test(waterfallOption(big, { money }).graphic[0].style.text), "a raised axis is labelled on the chart");
check(waterfallAxisMin(rows) === null, "a bridge with large steps keeps a zero axis");
const lbl = opt.series[1].label.formatter({ dataIndex: 1 });
check(lbl === "−P1375", "a fall is labelled with a minus sign");
const c = contributionOption(bridge.groups, { money });
check(c.xAxis.splitNumber <= 3 && c.xAxis.axisLabel.hideOverlap === true, "the category change axis keeps few ticks and hides labels that would overlap");
check(c._groups.join() === "Balls,Footwear" && c.series[0].data[1].value === -1280, "contribution: biggest change last (top of a horizontal bar chart)");
check(waterfallSummary(rows, money).startsWith("Prior period: P2500; Volume: minus P1375"), "text summary for screen readers");

// insights
const ins = [
  { insight_id: 1, status: "open", severity: "medium", impact_php: 10, org_code: "PSG", audience: "business", last_detected_at: "2026-12-01" },
  { insight_id: 2, status: "resolved", severity: "high", impact_php: 999, org_code: "PSG", audience: "business", last_detected_at: "2026-12-02" },
  { insight_id: 3, status: "in_action", severity: "high", impact_php: 5, org_code: "ZPU", audience: "business", last_detected_at: "2026-12-03" },
  { insight_id: 4, status: "acknowledged", severity: "high", impact_php: 50, org_code: "KPOP", audience: "data", last_detected_at: "2026-12-04" },
  { insight_id: 5, status: "dismissed", severity: "low", impact_php: null, org_code: "KPOP", audience: "data", last_detected_at: "2026-12-05" },
];
check(sortInsights(ins).map((i) => i.insight_id).join() === "4,3,1,2,5", "active first, then severity, then money at stake");
check(filterInsights(ins, {}).length === 3, "default filter: what still needs attention");
check(filterInsights(ins, { status: "all", org: "KPOP" }).length === 2 && filterInsights(ins, { status: "all", audience: "data" }).length === 2, "store and kind filters");
const cnt = insightCounts(ins);
check(cnt.active === 3 && cnt.high === 2 && cnt.unassigned === 2 && cnt.atStake === 65, "counts: 3 active, 2 high, 2 without an action, 65 at stake");
check(suggestedActionTitle({ rule_code: "category_margin_drop", subject: "Footwear", org_name: "ProSportsGear" }) === "Review Footwear pricing and costs at ProSportsGear", "suggested title uses the category and store");

// actions
const today = "2026-12-19";
const acts = [
  { action_id: 1, status: "open", due_date: "2026-12-18" },
  { action_id: 2, status: "in_progress", due_date: "2026-12-25" },
  { action_id: 3, status: "open", due_date: "2026-12-20" },
  { action_id: 4, status: "done", due_date: "2026-12-01", closed_at: "2026-12-05" },
  { action_id: 5, status: "done", due_date: "2026-12-01", closed_at: "2026-12-10" },
];
const g = groupActions(acts, today);
check(g.overdue.map((a) => a.action_id).join() === "1" && g.open.map((a) => a.action_id).join() === "3" && g.in_progress.length === 1, "overdue split from to-do");
check(g.done.map((a) => a.action_id).join() === "5,4", "done: most recently closed first");
check(dueLabel("2026-12-18", today, "open").text === "1 day overdue" && dueLabel("2026-12-20", today, "open").text === "Due tomorrow" && dueLabel("2026-12-19", today, "open").text === "Due today", "due labels");
check(dueLabel("2026-12-18", today, "done") === null, "closed actions have no due label");
check(defaultDue(today, "high") === "2026-12-26" && defaultDue(today, "medium") === "2027-01-02", "default due: 7 days for high, 14 otherwise");
check(canMove("open", "in_progress") && canMove("in_progress", "done") && !canMove("done", "open") && !canMove("cancelled", "done"), "allowed moves match the database");
check(ACTION_MOVES.in_progress.includes("open") === false, "work in progress cannot go back to to-do");

// outcomes
const base = { baseline: { value: 100, to: "2026-11-28" }, metric_better: "higher" };
check(outcomeVerdict({ ...base, outcome: { value: 120, same_window_as_baseline: false } }).state === "improved", "higher is better: up is improved");
check(outcomeVerdict({ ...base, metric_better: "lower", outcome: { value: 120 } }).state === "worse", "lower is better: up is worse");
check(outcomeVerdict({ ...base, outcome: { value: 100, same_window_as_baseline: true } }).state === "no_new_data", "same window: not measured yet, not 'no change'");
check(outcomeVerdict({ baseline: null, outcome: null }).state === "unmeasured", "no metric, no verdict");

// notifications and links
check(unreadCount([{ read_at: null }, { read_at: "x" }, {}]) === 2, "unread count");
check(safeLink("/action-center?insight=4") === "/action-center?insight=4", "in-app links are followed");
check(safeLink("https://evil.example") === null && safeLink("//evil.example") === null && safeLink("/x<script>") === null && safeLink(null) === null, "anything else is not");

// recognized measures
const r = recognizedRows([
  { net_sales_php: 100, net_sales_after_returns_php: 80, gross_profit_php: 40, gross_profit_after_returns_php: 25, net_sales_costed_php: 100, net_sales_costed_after_returns_php: 80, cogs_php: 60, cogs_after_returns_php: 55 },
]);
check(r.recognized && r.rows[0].net_sales_php === 80 && r.rows[0].net_sales_before_returns_php === 100 && r.rows[0].gross_profit_php === 25 && r.rows[0].cogs_php === 55, "after-returns figures replace the old ones");
const old = recognizedRows([{ net_sales_php: 100 }]);
check(!old.recognized && old.rows[0].net_sales_php === 100, "older rows pass through unchanged");
check(recognizedRows([{ net_sales_php: 0, net_sales_after_returns_php: -380, gross_profit_php: null, gross_profit_after_returns_php: -80 }]).rows[0].gross_profit_php === -80, "a returns-only day keeps its (negative) profit");

// prior period
const pp = priorPeriod("2026-11-01", "2026-11-28");
check(pp.prevFrom === "2026-10-04" && pp.prevTo === "2026-10-31", "prior period: same 28 days just before (matches the database default)");

// Optional: draw the chart options with ECharts on the server, to prove they render (when echarts is installed).
try {
  const echarts = await import("echarts");
  const chart = echarts.init(null, null, { renderer: "svg", ssr: true, width: 720, height: 320 });
  chart.setOption(opt);
  const svg = chart.renderToSVGString();
  chart.dispose();
  check(svg.startsWith("<svg") && svg.includes("Volume") && (svg.match(/<path/g) || []).length > 7, "ECharts draws the waterfall (server-side SVG)");
  if (process.env.WRITE_SVG) {
    const fs = await import("node:fs");
    fs.writeFileSync(process.env.WRITE_SVG, svg);
    const c2 = echarts.init(null, null, { renderer: "svg", ssr: true, width: 480, height: 200 });
    c2.setOption(c);
    fs.writeFileSync(process.env.WRITE_SVG.replace(/\.svg$/, "-groups.svg"), c2.renderToSVGString());
  }
} catch (e) {
  if (e && e.code !== "ERR_MODULE_NOT_FOUND") fails.push(`ECharts render failed: ${e.message}`);
}

if (fails.length) {
  console.error(`DECISION LOGIC: ${pass} passed, ${fails.length} failed`);
  for (const f of fails) console.error("  FAIL", f);
  process.exit(1);
}
console.log(`DECISION LOGIC: ${pass} passed, 0 failed`);
process.exit(0); // ECharts keeps a timer alive after a server-side render
