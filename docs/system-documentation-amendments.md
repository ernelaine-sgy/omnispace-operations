# Amendments to the OmniSpace System Documentation v1.0

Each amendment records where the build intentionally differs from the System Documentation, why, and the exact
replacement text. Status changes from **Proposed** to **Approved** only when the project owner approves it.

| Amendment | Status | Date |
|---|---|---|
| A1 missing unit cost | **Approved** | 2026-12-13 |
| A2 Processing status, return-line key | **Approved** | 2026-12-13 |
| A3 Unmapped channel | **Approved** | 2026-12-13 |

The original System Documentation v1.0 text is preserved unchanged; these amendments are read alongside it.

---

## A1: sale lines without unit cost (section 22.13, decision 1; also 20.3 and 22.6 Completeness)

**Status: Approved** by the project owner on 2026-12-13 (implemented as decision D22 in migrations 21, 23, 24 and the
reporting layer). The approval covers the documentation only; deployment is authorized separately (D23 to D25).

**Current text (22.13, decision 1):** "Confirmed: cost is required on every sale line and a line without it is
rejected, so margins are never inflated."
Related: 20.3 `unit_cost` ("Required: a line without cost is rejected, never set to 0"); 22.6 Completeness ("Cost,
price and quantity are present ... row is rejected").

**Why it must change:**
- KpopHAVEN PH records no unit cost anywhere, and some ProSportsGear PH lines have none.
- Contract v1.3, which the owner chose over section 20.8, sends such lines as `cost_basis = not_tracked` with
  `unit_cost = null`.
- Rejecting them would load **zero** KpopHAVEN sales and remove real revenue from every company total.

**Replacement text for 22.13, decision 1:**
> Amended (A1): a sale line without unit cost is loaded, never with a cost of 0. Its unit cost, cost of goods sold and
> gross profit are left empty (NULL). Revenue measures (gross sales, discounts, net sales, taxes, shipping, orders,
> units) include every line. Cost measures (cost of goods sold, gross profit, gross margin, operating profit,
> inventory value) are computed only from lines and products that have a cost, and every report that shows a cost
> measure also shows its cost coverage. The setting `require_unit_cost` restores the original rule (lines without
> cost are rejected to quarantine) if the organizations later supply cost for every line.

**Matching edits:**
- **20.3 `unit_cost`:** "Cost per unit at the time of sale. Empty when the organization does not track cost
  (cost_basis not_tracked); never set to 0. Rejected only when require_unit_cost is on."
- **20.3 `cogs` / `gross_profit`:** add "empty when unit_cost is empty".
- **22.6 Completeness:** "Price and quantity are present; cost is present or explicitly not tracked."
- **20.9, new entries:**
  - **Cost coverage** = net sales of lines with a cost divided by all net sales, for the same period and scope.
  - **Gross margin** = gross profit divided by the net sales *of lines with a cost* (so uncosted revenue never dilutes
    or inflates the margin).

**Reporting rules this amendment adds (binding on the reporting layer):**
1. A missing cost is never treated as 0, in any table, view or chart.
2. Gross profit, COGS and margin totals that include organizations or days with less than 100% cost coverage are
   labelled with their coverage (for example "Gross profit, 54% of net sales costed"). They are never presented as
   complete company-wide results.
3. When an organization has 0% coverage (KpopHAVEN today), its cost measures show "not tracked", not 0 and not a blank
   that reads as zero.

---

## A2: order status values (20.10) and returns grain key (20.3, 22.4)

**Status: Approved** by the project owner on 2026-12-13 (implemented in migrations 22 and 23, ADR 0006). Documentation
only; deployment is authorized separately.

**Order status (20.10):**
- **Current text:** order status "Completed, Pending, Cancelled".
- **Change:** add Processing, as contract v1.3 sends it.
- **Effect:** none on any measure, because sales measures count Completed only (20.7).

**Returns grain key (20.3 and 22.4):**
- **Current text:** the uniqueness test is org_key + source_return_id.
- **Change:** org_key + source_return_line_id. Contract v1.3 sends one record per returned line, and one return can
  hold several lines, so the old key would reject every multi-line return.
- **Effect:** the grain statement ("one row per returned line") is unchanged.

---

## A3: missing channel (20.2 dim_channel, 20.10)

**Status: Approved** by the project owner on 2026-12-13 (implemented in migrations 22 and 24, ADR 0006). Documentation
only; deployment is authorized separately.

**Current text:**
- 20.10 lists channel_type "Walk-in, Online".
- 7.4 already says "Unmapped categories or channels are loaded under Unmapped and flagged".

**Change:** add the dim_channel member (Unmapped, Unmapped) and allow Unmapped in channel_type.

**Why it matters:** neither approved store sends a channel today, so walk-in versus online share reports stay empty
until they do. The requirements document asks both stores where the channel is recorded.
