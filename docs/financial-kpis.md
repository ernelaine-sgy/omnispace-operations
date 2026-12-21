# Financial KPIs: definitions, rules and where they live

One calculation layer defines every financial figure OmniSpace shows:

- **Database:** `reporting.v_daily_financials` (one row per organization and day) and `api.financial_kpis_v1(from, to, orgs)`
  (migration 57). Targets, thresholds and the per-organization policy are tables in `reporting`.
- **Screens:** `lib/finance.js`. `summarizeDailyKpis` (lib/kpiMath.js) and the Executive Dashboard (lib/executive.js) use it,
  so BI Analytics, Organizations and the Executive Dashboard show the same numbers.
- **Tests:** `supabase/tests/m57_financial_kpis.sql` and `scripts/test_finance.mjs` check both against the same hand-worked
  fixture. The November 2026 live figures were reconciled with the warehouse facts to the centavo (see the PR).

## Definitions

| Measure | Formula | Notes |
|---|---|---|
| Gross Sales | Σ quantity × unit price of Completed lines | VAT and shipping excluded |
| Net Sales | Gross Sales − Discounts − Returns − Sales Allowances (± Super Admin corrections) | Refunds count on the return day. Allowances are recorded by no organization (N/A). A store that sends no returns has nothing deducted and its net sales are marked partial. |
| Other Operating Revenue | Shipping fees charged, when the organization's policy counts them | The only ordinary revenue outside product sales in the data. No service, rental, membership or event revenue exists in any store's records. |
| Total Revenue | Net Sales + Other Operating Revenue | Never Net Sales added to Total Revenue. VAT is collected for the government and never revenue. |
| COGS | Σ quantity × unit cost − cost of returned units that went back to stock | NULL when no line has a cost |
| Gross Profit | Revenue with a recorded cost − its cost | Revenue without a cost (KpopHAVEN's products, shipping fees) is left out of both sides; nothing is assumed to cost zero |
| Gross Profit Margin | Gross Profit ÷ revenue with a recorded cost × 100 | Shown with cost coverage (costed share of net sales). With every product costed and no other revenue it equals Gross Profit ÷ Total Revenue. |
| Net Sales Growth | (current − previous) ÷ previous × 100 | Only organizations whose data covers both whole periods; the group's growth uses those organizations and names them |
| Revenue Growth | the same on Total Revenue | |
| Completed Orders | distinct orders with status Completed | Pending, processing and cancelled orders are not sales |
| Average Order Value | order-day Net Sales of Completed orders ÷ Completed orders | Both sides count the same orders; later refunds do not lower orders they did not touch |
| Inventory Turnover | COGS ÷ average daily inventory value over the snapshot days in the period | Partial when snapshots cover under half the days or under 95% of products carry a cost |
| Operating Expenses | Σ expenses sent | Only ZPU sends them (from 11 Dec 2026) |
| Net Profit | not calculated | No organization sends all expenses and income tax |
| Target achievement | actual ÷ target × 100 | Revenue, net sales and orders targets are prorated by days; ratio targets use the month the period ends in |

Ratios are always computed from summed amounts, never averaged across organizations or days. The group's margin is
group gross profit ÷ group costed revenue.

## Policy per organization (`reporting.financial_policy`)

| | ZPU | ProSportsGear | KpopHAVEN |
|---|---|---|---|
| Product costs | yes (standard) | yes (at sale) | **no** |
| Returns | yes | yes | **no** (refunds are payment-level in the store) |
| Operating expenses | yes | no | no |
| Stock costs | yes | yes | no |
| Prices include VAT | no (12% sent apart) | no (12% sent apart) | **unknown** (no tax sent) |
| Shipping fees | other operating revenue | other operating revenue | other operating revenue |
| Pre-orders | recognized on completion | — | recognized on completion (no pre-order flag sent) |

Shipping fees are other operating revenue because the user chose "revenue = net sales + shipping fees" in Dec 2026
(PR 52). A Super Admin can switch an organization to "left out of revenue" on Data Integration → Financial Data & KPIs;
the change is audited and every screen follows it.

## Targets and thresholds

No target is seeded: a target must be approved. Super Admins set monthly targets per organization or for the group
(Data Integration → Financial Data & KPIs). The organizations' own monthly net sales targets (`core.fact_targets`) are
used when no approved target exists, and marked as such; ZPU's are system-generated (+5% over its own average).

Default thresholds are relative to each scope's own target, so no organization is held to another's benchmark:

| KPI | On target | Near target | Below target |
|---|---|---|---|
| Total revenue, net sales, completed orders | ≥ 100% of target | ≥ 90% | < 90% |
| Average order value | ≥ 100% | ≥ 95% | < 95% |
| Net sales growth | ≥ target | ≥ target − 5 pts | lower |
| Gross profit margin | ≥ target | ≥ target − 2 pts | lower |
| Inventory turnover | inside the organization's approved range | within 20% outside it | further out |

Inventory turnover has no default range: each organization needs its own (computer parts, sportswear and K-pop
merchandise turn at very different speeds).

## Executive insights (lib/finance.js `financialInsights`)

Each finding states the evidence (numbers only), the impact, possible causes to check (never stated as findings),
the next step, the owner and the follow-up KPI. Rules and limits (`INSIGHT_LIMITS`): revenue up with margin down
≥ 1 pt; gross sales up with net sales down; discounts and returns ≥ 10% of gross sales or up ≥ 2 pts; an organization's
revenue down ≥ 10%; orders up with AOV down ≥ 5%; one organization ≥ 60% of group revenue; a KPI below its target;
an organization that sends no costs or returns. The Action Center rules (sales drop, margin drop, stock cover, excess
stock, target pace, stale data, held records, reconciliation) are unchanged.

## Visualizations

| Visual | Business question | Dimensions | Measures | Comparison | Where |
|---|---|---|---|---|---|
| KPI cards + detail | Are we on target? | group, organization | the seven KPIs | previous period, target | Executive Dashboard |
| Gross → net → revenue | Where does revenue go between list price and the books? | group | gross, discounts, returns, allowances, net, other revenue, revenue, VAT | – | Net sales and Total revenue details |
| Organization comparison trend | Which organization is growing? | organization × day/week/month/year | total revenue, net, gross, gross profit, refunds, expenses, orders | any period (PR 55) | BI Analytics |
| Organization share | Where does revenue come from? | organization | net sales, gross profit | – | Executive Dashboard |
| Concentration finding | Do we depend on one organization? | organization | revenue share | – | Executive findings |
| Profit bridge | Why did gross profit change? | volume, price, cost, discounts, returns | gross profit | previous period | Executive Dashboard |
| Month against target | Will we make this month? | organization | net sales, pace | monthly target | Executive Dashboard |
| Category and product profitability | Which products carry the margin? | category, product | sales before returns, COGS, GP, margin | – | Organization → Profitability, OLAP |

When Total Revenue equals Net Sales (no shipping fees), the cards still show both, and the reconciliation shows other
operating revenue as ₱0, so the equality is explained rather than drawn as two series.

## OLAP

Slice, dice, roll-up, drill-down, pivot and drill-through exist (OLAP Explorer, `api.olap`, `api.drill_lines_v1`).
OLAP measures are on sale lines, so its "Sales before returns" is before returns and labelled so; net sales after returns,
total revenue and margins after returns are in the KPI layer. Revenue type, order status, customer segment and supplier
dimensions are not in `v_olap_sales`; they are left for the OLAP branch (database update 34) so the two changes do not
conflict.

## Warehouse model (logical)

| Logical table | Physical | Grain | Key | Notes |
|---|---|---|---|---|
| Fact Sales / Fact Orders / Fact Discounts | `core.fact_sales_line` | order line | org + source_order_line_id | orders = distinct source_order_id; discounts per line |
| Fact Returns | `core.fact_returns` | returned line | org + source_return_line_id | refund excluding VAT, cost reversal via the original line |
| Fact Revenue | `reporting.v_daily_financials` (view) | organization × day | org_key + date_key | derived from sales and returns, so revenue is never stored twice |
| Fact Inventory | `core.fact_inventory_snapshot` | product × day | org + date + product | value per day in `reporting.v_inventory_daily` |
| Fact Expenses | `core.fact_expenses` | expense entry | org + source_expense_id | |
| Fact Payments | not built | – | – | payments are not revenue and are not in the contract |
| Dim Organization, Date, Product, Category, Customer, Sales Channel | `org.organization`, `core.dim_*` | | | |
| Dim Revenue Type | not built | | | the policy table classifies shipping fees; no other stream exists |
| Dim Supplier | contract v1.4 receipts (`core.fact_purchase_receipts`) | | | not linked to products yet |

## Synchronization (proposed; current state)

| Data | Proposed | Today |
|---|---|---|
| Orders, returns, inventory | every 15–60 min, webhooks for pushes | every 30 min (GitHub Actions warehouse sync) + store push webhook (migration 35) |
| Products, costs | 1–6 h / daily | the same 30-minute sync |
| Other revenue, expenses | daily | ZPU expenses in the 30-minute sync |
| Reconciliation, aggregates | daily | after every load (control totals, summary rebuild) |
