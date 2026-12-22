// Tests for the Top Customers view model and its demo answer (lib/topCustomers.js). The database rules themselves are
// tested in supabase/tests/m60_top_customers.sql. No database, no browser:   node scripts/test_top_customers.mjs
import { PRIVACY_TABLE, accountCard, coverageNotes, customerRows, demoTopCustomers, groupCount, listText } from "../lib/topCustomers.js";

let pass = 0;
let fail = 0;
function check(ok, name, detail = "") {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${!ok && detail ? `\n      ${detail}` : ""}`);
}
const money = (v) => `PHP ${v}`;
const ADMIN_ONLY = ["customer_id", "lifetime_orders", "lifetime_net_sales_php", "first_order_date", "last_order_date", "account_status", "location"];
const PII = ["full_name", "phone", "email", "home_address", "password"];

console.log("== A: the privacy table");
{
  const fields = PRIVACY_TABLE.map((p) => p.field);
  check(fields.length === 11 && ["Customer ID", "Full name", "Phone number", "Email address", "Home address", "City / province", "Date registered",
    "Account status", "Purchase history", "Total spending", "Password"].every((f) => fields.includes(f)), "all eleven fields of the course table are covered");
  check(PRIVACY_TABLE.find((p) => p.field === "Password").executive === "Prohibited" && PRIVACY_TABLE.find((p) => p.field === "Password").super_admin === "Prohibited", "password is prohibited for both roles");
  check(PRIVACY_TABLE.filter((p) => ["Full name", "Phone number", "Email address", "Home address"].includes(p.field)).every((p) => p.executive === "Hidden"), "contact details are hidden from Executives");
}

console.log("== B: rows from the database answer");
{
  const exec = { role: "executive", top: [{ rank: 1, label: "Customer 1", org_code: "ZPU", org_name: "ZPU", net_sales_php: "9600.00", orders: 1, avg_order_php: "9600.00", share_pct: "7.06" }] };
  const r = customerRows(exec)[0];
  check(r.label === "Customer 1" && r.net === 9600 && Math.abs(r.share - 0.0706) < 1e-9, "an Executive row shows the rank label, spending and share");
  check(r.lifetimeNet === undefined && r.location === undefined && r.status === undefined, "an Executive row carries no Super Admin fields");
  check(accountCard(r, money) === null, "no account card can be built for an Executive row");
  // even if a wrong answer arrived with extra fields, the Executive layout does not pick them up
  const leaky = customerRows({ role: "executive", top: [{ ...exec.top[0], customer_id: "ZPU-CUS-AAAAAAAAAA", location: "X" }] })[0];
  check(leaky.label === "Customer 1" && leaky.location === undefined, "an Executive row ignores identifiers it should never have received");
  const admin = { role: "super_admin", top: [{ rank: 1, customer_id: "PSG-CUS-0A1B2C3D4E", org_code: "PSG", org_name: "ProGear", net_sales_php: 7000, orders: 2,
    lifetime_orders: 3, lifetime_net_sales_php: 8000, first_order_date: "2025-06-10", last_order_date: "2026-11-12", account_status: "Active", location: null }] };
  const a = customerRows(admin)[0];
  check(a.label === "PSG-CUS-0A1B2C3D4E" && a.key === a.label, "a Super Admin row is keyed and labelled by the pseudonym");
  const card = Object.fromEntries(accountCard(a, money));
  check(card["Full name"] === "Restricted" && card["Phone number"] === "Restricted" && card["Email address"] === "Restricted", "the account card shows contact fields as restricted");
  check(card.Location === "Not sent by the store" && card["Total orders"] === "3" && card["Lifetime spending"] === "PHP 8000", "the account card shows lifetime totals and an honest empty location");
}

console.log("== C: small groups and coverage");
{
  check(groupCount(null, true) === "Fewer than 5" && groupCount(12, false) === "12" && groupCount(null, false) === "Fewer than 5", "withheld counts read 'Fewer than 5', never 0");
  const notes = coverageNotes({ min_group: 5, organizations: [
    { org_name: "KpopHAVEN PH", sends_customer_key: false, customers: 0 },
    { org_name: "ZPU Computers PH", sends_customer_key: false, customers: 0 },
    { org_name: "ProGear Sports", sends_customer_key: true, customers: 3 },
  ] });
  check(notes.length === 2 && notes[0].startsWith("KpopHAVEN PH and ZPU Computers PH send no customer key"), "organizations without a customer key are named", notes[0]);
  check(notes[1].includes("ProGear Sports had fewer than 5"), "an organization with too few customers is explained", notes[1]);
  check(listText(["A", "B", "C"]) === "A, B and C", "lists read naturally");
}

console.log("== D: the demo answer follows the same rules");
{
  const e = demoTopCustomers({ role: "executive", from: "2026-11-21", to: "2026-12-20" });
  const s = demoTopCustomers({ role: "super_admin", from: "2026-11-21", to: "2026-12-20" });
  check(e.top.length === 10 && s.top.length === 10, "ten rows by default");
  check(e.top.every((c) => ADMIN_ONLY.every((k) => !(k in c))), "demo Executive rows have no identifier, dates, status or location");
  check([...e.top, ...s.top].every((c) => PII.every((k) => !(k in c))), "no demo row has a name, contact, address or password");
  check(s.top.every((c) => /^[A-Z]+-CUS-[0-9A-F]{10}$/.test(c.customer_id)), "demo Super Admin rows use pseudonyms");
  check(e.top.every((c, i) => i === 0 || Number(e.top[i - 1].net_sales_php) >= Number(c.net_sales_php)), "rows are ordered by spending");
  check(e.spend_bands.every((b) => b.suppressed ? b.customers == null && b.net_sales_php == null : true), "demo bands hide groups of fewer than 5");
  check(JSON.stringify(demoTopCustomers({ role: "executive", from: "2026-11-21", to: "2026-12-20" })) === JSON.stringify(e), "the demo is the same every time for a period");
  const psg = demoTopCustomers({ role: "executive", from: "2026-11-21", to: "2026-12-20", orgCode: "PSG" });
  check(psg.top.every((c) => c.org_code === "PSG") && psg.organizations.length === 1, "the organization filter applies to the demo");
  check(e.organizations.find((o) => o.org_code === "KPOP").sends_customer_key === false, "the demo shows KpopHAVEN without a customer key, as today");
  const card = demoTopCustomers({ role: "super_admin", from: "2026-11-22", to: "2026-12-21", limit: 5 });
  check(card.top.length === 5 && customerRows(card).every((r) => /-CUS-/.test(r.label)), "the System Dashboard card asks for 5 rows and shows pseudonyms");
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
