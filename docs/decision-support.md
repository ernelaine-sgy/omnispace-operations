# Decision support: schema, API and acceptance (phase 1)

Migrations `20261212000040_semantic_layer.sql`, `…041_profit_bridge_and_drill_through.sql` and
`…042_decision_support.sql`. Decisions behind them are in [ADR 0009](adr/0009-decision-support-phase1.md).

All browser calls go through the `api` schema. Every function below checks `app.is_active()` (an approved account)
unless marked otherwise (`NOT_ACTIVE` otherwise); errors come back as Postgres exceptions with the codes listed.

## Read views

| View | Rows |
|---|---|
| `api.v_metric_definitions` | One row per KPI: name, formula, grain, source, time basis, refresh, empty rule, additivity, owner, status, `available`, `missing_data` |
| `api.v_daily_kpis` | As before, plus `net_sales_after_returns_php`, `cost_reversal_php`, `cogs_after_returns_php`, `gross_profit_after_returns_php`, `net_sales_costed_after_returns_php`, `returned_units_without_cost` |
| `api.v_category_map` | Each store's source category, the mapped category and department, product count |
| `api.v_insights` | Insights with rule, store, severity, status, evidence, where to investigate, open action count |
| `api.v_actions` | Actions with owner and creator names, insight, metric, baseline, outcome, `is_overdue` |
| `api.v_action_events` | Append-only history of insights and actions |
| `api.v_insight_rules` | Rules with thresholds and whether they are on |
| `api.v_my_notifications` | The signed-in person's own notifications only |
| `api.v_assignable_people` | Active people an action can be given to |

## Functions

| Function | Who | Does |
|---|---|---|
| `api.kpi_summary_v1(p_from, p_to, p_org_codes)` | active | Totals per store and for all stores, ratios from sums, growth against the period before |
| `api.profit_bridge_v1(p_from, p_to, p_prev_from, p_prev_to, p_org_codes, p_group_by, p_filters)` | active | Opening and closing gross profit, five steps, rounding, cost coverage, the same by group. `p_group_by` and filters use organization, department, category, subcategory, brand, product, channel, platform, year, quarter, month or day. Errors `BAD_GROUP`, `BAD_DATE_RANGE`, `BAD_FILTERS`, `UNKNOWN_FILTER_DIMENSION` |
| `api.drill_lines_v1(p_from, p_to, p_org_codes, p_filters, p_kind, p_sort, p_page, p_page_size)` | active | Sales or return lines with whole-selection totals; `p_page_size` ≤ 200. Errors `BAD_PAGE`, `BAD_KIND`, `BAD_SORT`, `UNKNOWN_FILTER_DIMENSION` |
| `api.insight_acknowledge(p_insight_id, p_note)` | active | Marks an insight as seen |
| `api.insight_dismiss(p_insight_id, p_reason)` | active | Dismisses with a required reason; the rule stays quiet for `suppress_days` |
| `api.action_create(p_title, p_owner_id, p_due_date, p_insight_id, p_description, p_priority, p_metric_code, p_org_code)` | active | Creates an action, takes the KPI baseline, notifies the owner |
| `api.action_update(p_action_id, p_status, p_owner_id, p_due_date, p_decision, p_note)` | owner, creator or Super Admin | Start, reassign, move the due date, record the decision, cancel (note required). Error `INVALID_TRANSITION` |
| `api.action_close(p_action_id, p_outcome_note)` | owner, creator or Super Admin | Closes with a note, measures the outcome, resolves the insight |
| `api.notifications_mark_read(p_ids)` | active | Marks own notifications read (all when `p_ids` is null) |
| `api.admin_map_category(p_org_code, p_source_category, p_category_name)` | Super Admin, MFA | Remaps a store category; audited |
| `api.admin_set_insight_rule(p_rule_code, p_enabled, p_params)` | Super Admin, MFA | Turns a rule on or off or changes known numeric thresholds; audited |
| `api.admin_evaluate_insights()` | Super Admin, MFA | Runs the rules now |
| `decision.evaluate()` | `omnispace_worker` only | Runs the rules; called by `bridge/central_sync.sh` after each sync. A failure is logged and never fails the sync |

## Insight rules (seeded thresholds)

| Rule | Fires when | Default |
|---|---|---|
| `sales_drop` | Net sales in the last window fall against the window before | 28 days, 15% (high at 30%) |
| `margin_drop` | Gross margin falls, in points | 2 points (high at 5), net sales at least ₱10,000 |
| `category_margin_drop` | A category with a real share of sales loses margin | 5 points (high at 10), share at least 5% |
| `stock_cover_low` | Products that sell have fewer days of cover left | 14 days |
| `excess_stock` | Stock would last longer than the limit, or did not sell | 180 days, at least 5% of stock value |
| `target_pace` | Month-to-date net sales are behind the pace to the target | under 90% of pace (high under 75%), after 7 days |
| `data_stale` | The newest successful sync is old | 26 hours (high at 72) |
| `held_records` | Records are held in quarantine | 1 (high at 1,000) |
| `reconciliation_mismatch` | Warehouse daily totals differ from the store's own | 1 day |

## Acceptance criteria and results (2026-12-19, local PostgreSQL 16)

| Criterion | Test | Result |
|---|---|---|
| Existing KPI columns keep their meaning; after-returns columns add up | `supabase/tests/m40_decision.sql` | pass |
| Ratios come from sums; growth only with both periods | m40 | pass |
| Profit bridge: opening + steps + rounding = closing, by total and by group | m40, `scripts/test_decision.mjs` | pass |
| Drill-through totals match the bridge for the same selection; customers masked; page and filter limits | m40 | pass |
| Each rule fires on its fixture; dedupe, clear, suppress after dismiss | m40 | pass |
| Only the worker runs `decision.evaluate()`; admin run needs MFA | m40 | pass |
| Action life cycle, allowed moves, notes required, baseline and outcome measured | m40 | pass |
| Notifications: own rows only, in-app links only | m40 | pass |
| Insight text shows money with the peso sign | m40 | pass |
| Rule thresholds: MFA, known parameters only, audited | m40 | pass |
| New schema has RLS on every table and no grants to `anon` | `scripts/audit-rls.sql`, m1 | pass |
| Rollback restores the earlier views and functions exactly; second run refused; roll forward passes | `scripts/test_rollback.sh m40` | pass |
| Earlier milestones unchanged | `scripts/run_local_tests.sh` (M1 to M6, 31 to 33) | pass |
| Screen logic: sorting, filters, due labels, outcome verdict, waterfall rows and axis, safe links | `scripts/test_decision.mjs` (47 checks) | pass |
| Charts render with ECharts (server-side SVG) | `scripts/test_decision.mjs` | pass |
| Existing screens unchanged | `test_executive_view.mjs` (93), `test_olap_explorer.mjs` (67) | pass |
| App builds | `npx next build` | pass |

## Deploying

1. Apply migrations 40, 41 and 42 to the central project (owner's yes needed).
2. Merge the phase 1 pull request. Before step 1, the new screens show "not available yet" and the existing screens
   behave as today.
3. The next sync runs the rules. To see insights at once, a Super Admin can press "Run rules now" on the Rules tab.
4. To undo: run `supabase/rollback/rollback_m40_decision.sql` as the database owner.
