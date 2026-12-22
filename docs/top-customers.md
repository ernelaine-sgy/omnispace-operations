# Top Customers and customer privacy

BI Analytics → **Customers** shows the top 10 customers for the period across all organizations and the top 10 of each
organization, each row with every detail the viewer's role may see, and the customer base around them. The privacy
rules are enforced in the database and are not repeated on screen. The database decides what each role receives
(`api.top_customers_v1`, migration 60); the screen only lays it out.

Super Admins also see a **Top customers, last 30 days** card (top 10, pseudonyms only) on the System Dashboard, with a
link to the full tab. Both roles see customers' names masked to the first letter of each word, for example
`E******** S*` (migration 62). It reads once when the page opens, because each Super Admin read is written to the activity log.

## What OmniSpace knows about customers

Checked against the sync contract and the live warehouse on 21 Dec 2026.

| Field | Sent by the stores? | Note |
|---|---|---|
| Customer key (`customer_ref`) | ProGear, KpopHAVEN and ZPU (store update 050) | An opaque store code. The contract rejects e-mail addresses and phone numbers. |
| Masked name (`customer_name_masked`) | ProGear, KpopHAVEN and ZPU after their store update 050 | Masked in the store's own database before it is sent: each word's first letter, then one star per remaining letter (1 to 9), at most five words. The loader quarantines and the database refuses anything else. ProGear's history customers have no name on file, so they show without one. |
| Full name, phone, e-mail, home address, password | No | Never sent, never stored. |
| City and province | ProGear, KpopHAVEN and ZPU after their store update 051 | City and province only, never the street: ProGear from three-part delivery addresses, KpopHAVEN from delivery orders' snapshot (pickups send none), ZPU from the city its address names (Bacolod, Talisay or Silay; province Negros Occidental). ProGear's history sales carry no real address, so its history customers have no city. |
| Date registered | No | OmniSpace uses the date of the customer's first completed order instead. |
| Account status | No | OmniSpace reads it from orders: Active means a completed order in the 90 days up to the end of the period. |

## What each role sees

| Customer details | Executive | Super Admin |
|---|---|---|
| Customer ID | A rank only, so spending stays anonymized | Keyed pseudonym, e.g. `PSG-CUS-3F9A0C7B21` |
| Name | Masked, e.g. `E******** S*` ("Customer 1" when the store sent none) | Masked, beside the pseudonym ("Not sent" when the store sent none) |
| Phone, e-mail, home address | Hidden | Restricted: not held by OmniSpace |
| City / province | Aggregated, groups of 5 or more | From the order's city, when the store sends it |
| Date registered | Aggregated by year of first order | First order date |
| Account status | Aggregated (active / inactive counts) | Active or Inactive, read from orders |
| Purchase history | Anonymized analytics only | Restricted: no order lines or products are returned |
| Total spending | Anonymized analytics | Pseudonymized (period and lifetime) |
| Password | Prohibited | Prohibited |

Store accounts cannot call the function. Every Super Admin call is written to the audit log (period, organizations
and row count; no customer codes).

## How the rules are enforced

- **Pseudonyms.** `ORG-CUS-` + the first 10 hex characters of HMAC-SHA256(organization key and store customer code,
  secret). The secret sits in `privacy.customer_pseudonym_secret`, which no signed-in user can read, and the HMAC function
  cannot be called from the API, so nobody can turn a store's own customer codes into pseudonyms to match them up.
  The store's own code never leaves the database.
- **Small groups.** No list row, band, year, status count or place describes fewer than 5 customers. An organization
  with fewer than 5 identified customers in the period is counted but not listed.
- **Spending** is net sales after returns: completed sales on the order day, less refunds on the return day for
  organizations whose financial policy says they send returns (`reporting.financial_policy`), the same rule as
  `reporting.v_daily_financials`. Organization totals reconcile with the financial KPI layer.

## What would make it fuller (store-side, not yet requested)

1. **KpopHAVEN and ZPU:** send `customer_ref` as a keyed hash made in the store's own database, for example
   `kph1_` + base64url(HMAC-SHA256(customer id, a secret the store keeps)), 48 characters. OmniSpace never needs the
   real customer id.
2. **All stores:** fill `city` and `province` on order lines from the delivery address (city level only, never the
   street).
3. Masked phone and e-mail (`09** *** 4567`, `j***@gmail.com`) would need the stores to send values already masked at
   the source. OmniSpace does not need them for Top Customers, so this is not proposed.

## Speed

Migration 61 decides the organizations in view once per call instead of once per sale line. On the live
warehouse a call as an Executive then takes about 0.2 seconds for 30 days and 0.6 seconds for all time (measured 22 Dec
2026), well inside the 8-second limit for signed-in users. Migrations 60 and 61 are live.

## Tests

- `supabase/tests/m60_top_customers.sql`: 46 checks on fictional customers (spending, refunds, cancelled orders,
  policy, role shapes, small groups, pseudonym secrecy, audit). Five deliberate breaks of the function were each
  caught.
- `scripts/test_rollback.sh m60` and `m61`: each rollback restores the exact earlier database.
- `scripts/test_top_customers.mjs`: the screen's view model and the demo answer follow the same rules.
