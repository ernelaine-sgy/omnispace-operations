// Tests for the Top Customers view model and its demo answer (lib/topCustomers.js). The database rules themselves are
// tested in supabase/tests/m60_top_customers.sql. No database, no browser:   node scripts/test_top_customers.mjs
import { coverageNotes, customerRows, demoTopCustomers, groupCount, listText, maskedName } from "../lib/topCustomers.js";

let pass = 0;
let fail = 0;
function check(ok, name, detail = "") {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${!ok && detail ? `\n      ${detail}` : ""}`);
}
const ADMIN_ONLY = ["customer_id", "lifetime_orders", "lifetime_net_sales_php", "first_order_date", "last_order_date", "account_status", "location"];
const PII = ["full_name", "phone", "email", "home_address", "password"];

console.log("== B: rows from the database answer");
{
  const exec = { role: "executive", top: [{ rank: 1, label: "Customer 1", org_code: "ZPU", org_name: "ZPU", net_sales_php: "9600.00", orders: 1, avg_order_php: "9600.00", share_pct: "7.06" }] };
  const r = customerRows(exec)[0];
  check(r.label === "Customer 1" && r.net === 9600 && Math.abs(r.share - 0.0706) < 1e-9, "an Executive row shows the rank label, spending and share");
  check(r.lifetimeNet === undefined && r.location === undefined && r.status === undefined, "an Executive row carries no Super Admin fields");
  // even if a wrong answer arrived with extra fields, the Executive layout does not pick them up
  const leaky = customerRows({ role: "executive", top: [{ ...exec.top[0], customer_id: "ZPU-CUS-AAAAAAAAAA", location: "X" }] })[0];
  check(leaky.label === "Customer 1" && leaky.location === undefined, "an Executive row ignores identifiers it should never have received");
  const admin = { role: "super_admin", top: [{ rank: 1, customer_id: "PSG-CUS-0A1B2C3D4E", org_code: "PSG", org_name: "ProGear", net_sales_php: 7000, orders: 2,
    lifetime_orders: 3, lifetime_net_sales_php: 8000, first_order_date: "2025-06-10", last_order_date: "2026-11-12", account_status: "Active", location: null }] };
  const a = customerRows(admin)[0];
  check(a.label === "PSG-CUS-0A1B2C3D4E" && a.key === a.label, "a Super Admin row is keyed and labelled by the pseudonym");
  check(a.lifetimeOrders === 3 && a.lifetimeNet === 8000 && a.firstOrder === "2025-06-10" && a.status === "Active" && a.location === null,
    "a Super Admin row carries the allowed details: lifetime totals, first order, status and an honest empty location");
}

console.log("== B2: masked names");
{
  check(maskedName("E******** S*") === "E******** S*" && maskedName("J*** D*** C***") === "J*** D*** C***" && maskedName("Ñ**** A*") === "Ñ**** A*",
    "masked names in the stores' form are accepted");
  check(["Ernelaine Sy", "E. S*", "E S", "E* 1*", "A* B* C* D* E* F*", "E********** S*", "", null, 42].every((v) => maskedName(v) === null),
    "anything that is not a masked name is refused (real names, initials, digits, too many words or stars)");
  const exec = { role: "executive", top: [
    { rank: 1, label: "E******** S*", name: "E******** S*", org_code: "KPOP", org_name: "KpopHAVEN PH", net_sales_php: 100, orders: 1 },
    { rank: 2, label: "Customer 2", name: null, org_code: "KPOP", org_name: "KpopHAVEN PH", net_sales_php: 90, orders: 1 },
    { rank: 3, label: "Ernelaine Sy", name: "Ernelaine Sy", org_code: "KPOP", org_name: "KpopHAVEN PH", net_sales_php: 80, orders: 1 },
  ] };
  const rows = customerRows(exec);
  check(rows[0].label === "E******** S*", "Executives see the masked name in place of the rank label");
  check(rows[1].label === "Customer 2" && rows[1].name === null, "with no name sent, the label stays \"Customer N\"");
  check(rows[2].label === "Customer 3" && rows[2].name === null, "a name that is not masked is never shown, even if a wrong answer carried one");
  const admin = customerRows({ role: "super_admin", top: [{ rank: 1, customer_id: "KPOP-CUS-0A1B2C3D4E", name: "C**** D*", org_code: "KPOP", org_name: "KpopHAVEN PH", net_sales_php: 1, orders: 1 }] })[0];
  check(admin.label === "KPOP-CUS-0A1B2C3D4E" && admin.name === "C**** D*", "Super Admins see the pseudonym and the masked name beside it");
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
  check(e.organizations.find((o) => o.org_code === "KPOP").sends_customer_key === true, "the demo shows KpopHAVEN with customer codes, as after its store update");
  check([...e.top, ...s.top].every((c) => c.name === null || maskedName(c.name) === c.name), "demo names are all masked (or absent)");
  check(e.top.every((c) => c.label === (c.name || `Customer ${c.rank}`)), "demo Executive labels are the masked name or \"Customer N\"");
  check(e.top.some((c) => c.name) && e.top.some((c) => !c.name), "the demo shows both a named and an unnamed customer");
  const card = demoTopCustomers({ role: "super_admin", from: "2026-11-22", to: "2026-12-21", limit: 10 });
  check(card.top.length === 10 && customerRows(card).every((r) => /-CUS-/.test(r.label)), "the System Dashboard card asks for 10 rows and shows pseudonyms");
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
