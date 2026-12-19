# ADR 0009: decision support, phase 1 (migrations 40 to 42)

Status: **built and tested locally** (2026-12-19). **Not applied to the central project.** Needs the project owner's
yes to apply migrations 40, 41 and 42, then a merge of the phase 1 pull request.

Reference: "OmniSpace Operations — Enterprise BI Expanded Development Specification", sections 05 (Executive Action
Center), 07 (semantic layer and KPI governance), 09 (decision support) and 11 (notifications). The gap analysis and
roadmap that place this phase first are in the Claude Doc "OmniSpace enterprise BI: gap analysis and roadmap".

## What phase 1 adds

The path from a number to a decision: a governed KPI definition, a signal that something changed, the reason it
changed, the transactions behind it, an owner and due date, and the measured result.

| Layer | Added |
|---|---|
| Semantic layer (m40) | `reporting.metric_definition` (20 KPIs, 3 marked as waiting for store data), returns counted on the return date, cost reversal, category mapping, `api.kpi_summary_v1` |
| Diagnostics (m41) | `api.profit_bridge_v1` (gross profit bridge that adds up exactly), `api.drill_lines_v1` (paged transactions with masked customers) |
| Decision support (m42) | schema `decision`: 9 insight rules, insights, actions with an append-only history, in-app notifications, `decision.evaluate()` after each sync |
| Screens | Action Center, KPI Dictionary, profit bridge panel on Executive and Organizations, drill-through drawer, notification bell, Category Mapping tab |

## Decisions

1. **Net sales after returns is the recognized figure.** Refunds count on the return date, not the order date, so a
   closed day never changes when a refund arrives later. Cost comes back to gross profit with the refund unless the
   store says the item was not restocked. The existing columns of `v_daily_kpis` keep their meaning and position;
   the after-returns columns are added at the end, so nothing that reads the view today breaks. Proposed until
   Finance approves (specification 07); the KPI Dictionary shows each definition as Proposed.
2. **Ratios are worked out from summed amounts**, never by averaging store percentages. Growth is shown only when a
   store has data in both periods.
3. **The profit bridge reconciles exactly.** Volume = (U1−U0)(p0−c0); price and mix = G1−U1·p0; unit cost =
   −(C1−U1·c0); discounts = −ΔD; returns = −ΔR + Δcost reversal. Rounding left over after the steps goes into price
   and mix and is reported, so opening + steps = closing to the centavo. Breakdowns use an allow-list of dimensions.
4. **Drill-through never shows a customer identity.** Customers show as `C-` and the first 8 characters of an MD5
   of store and customer id, or "Walk-in or unknown". Pages are at most 200 rows; CSV export is capped at 5,000 rows
   and written to the audit log with its filters.
5. **Insights come from rules, not models.** Each rule has a few named numeric thresholds that a Super Admin can
   change with MFA (audited); unknown parameters are refused. Rules run after every successful sync as the worker,
   and an admin can run them on demand. One open insight per rule, store and subject; a cleared condition closes
   it; a dismissed one stays quiet for the rule's `suppress_days`.
6. **Insights suggest; they never act.** Nothing in `decision` writes to a store system or to warehouse data. An
   action is a commitment between people, with an owner, a due date and a closing note. Closing measures the same
   KPI over a window of the same length after the action started, against the baseline taken when it was created.
7. **Notifications are in-app only.** Email waits for a decision on the sender and the opt-in (open question in the
   roadmap). A notification link must be an in-app path, so a notification can never send someone off the site.
8. **One hook for store-level access.** `app.can_see_org(org_key)` returns `app.is_active()` today; every new view
   calls it, so store accounts (roadmap phase 2) change one function instead of every view.
9. **Category mapping starts 1:1.** Each store's own category labels are mapped under the store's department
   (KpopHAVEN to K-pop Merchandise, ProSportsGear to Sports, ZPU to Computers and Electronics). An admin can remap a
   label; the map is applied to products at once and audited.
10. **Charts use ECharts with the SVG renderer.** Chart options are pure functions of the data and a palette, so they
    are tested without a browser; every chart has a text summary and a table for screen readers.
11. **Rollback is scripted.** `supabase/rollback/rollback_m40_decision.sql` drops what 41 and 42 added, restores the
    m26/m27 views and `reporting.rebuild` exactly, and is tested by fingerprint (`scripts/test_rollback.sh m40`).

## Not in phase 1, and why

| Item | Waits for |
|---|---|
| Sell-through, on-time delivery, pre-order fulfillment | Store data that contract v1.3 does not carry (receipts, deliveries, pre-orders) |
| Store-scoped accounts and inter-organization collaboration | Roadmap phase 2 |
| Forecasting and anomaly models | Roadmap phase 5; needs more history than 90 days |
| Email notifications | A decision on sender and opt-in |
