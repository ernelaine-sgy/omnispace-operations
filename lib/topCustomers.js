// Top Customers: what each role may see about customers, and the view model for the Customers tab of BI Analytics.
// The database decides what is returned (api.top_customers_v1, migration 60); this file only lays it out, and builds
// the browser-only demo answer in the same shape. Nothing here can show more than the database sent.
//
// Privacy table (course specification, Dec 2026):
//   field              Executive               Super Admin
//   Customer ID        pseudonymized           pseudonymized
//   Full name          hidden                  restricted
//   Phone / e-mail     hidden                  masked
//   Home address       hidden                  restricted
//   City / province    aggregated              allowed when necessary
//   Date registered    aggregated              allowed when necessary
//   Account status     aggregated              allowed when necessary
//   Purchase history   anonymized analytics    restricted
//   Total spending     anonymized analytics    pseudonymized
//   Password           prohibited              prohibited
// OmniSpace never receives names, phones, e-mails, addresses or passwords (the sync contract rejects them), so for
// those rows the strongest form of the rule already holds: there is nothing to show or to mask.

export const PRIVACY_TABLE = [
  { field: "Customer ID", executive: "Pseudonymized: shown as a rank only", super_admin: "Pseudonymized (keyed code)" },
  { field: "Full name", executive: "Hidden", super_admin: "Restricted: not held by OmniSpace" },
  { field: "Phone number", executive: "Hidden", super_admin: "Restricted: not held by OmniSpace" },
  { field: "Email address", executive: "Hidden", super_admin: "Restricted: not held by OmniSpace" },
  { field: "Home address", executive: "Hidden", super_admin: "Restricted: not held by OmniSpace" },
  { field: "City / province", executive: "Aggregated", super_admin: "Shown, from the order's city" },
  { field: "Date registered", executive: "Aggregated (year of first order)", super_admin: "First order date" },
  { field: "Account status", executive: "Aggregated", super_admin: "Shown, read from orders" },
  { field: "Purchase history", executive: "Anonymized analytics", super_admin: "Restricted: no order lines" },
  { field: "Total spending", executive: "Anonymized analytics", super_admin: "Pseudonymized" },
  { field: "Password", executive: "Prohibited", super_admin: "Prohibited" },
];

export const RESTRICTED_NOTE =
  "Full details require authorized access and a documented lawful purpose. OmniSpace does not hold customers' names, " +
  "contacts or addresses; they stay in each store's own system.";

const num = (v) => (v == null || v === "" ? null : Number(v));

// One display row per customer in the ranked list. Executives get a rank label; Super Admins the pseudonym.
export function customerRows(result) {
  const admin = result?.role === "super_admin";
  return (result?.top || []).map((c) => ({
    key: admin ? c.customer_id : `rank-${c.rank}`,
    rank: c.rank,
    label: admin ? c.customer_id : c.label || `Customer ${c.rank}`,
    orgCode: c.org_code,
    orgName: c.org_name,
    net: num(c.net_sales_php) ?? 0,
    orders: num(c.orders) ?? 0,
    avgOrder: num(c.avg_order_php),
    share: c.share_pct == null ? null : Number(c.share_pct) / 100,
    // Super Admin only (absent for Executives, because the database never sends them)
    lifetimeOrders: admin ? num(c.lifetime_orders) : undefined,
    lifetimeNet: admin ? num(c.lifetime_net_sales_php) : undefined,
    firstOrder: admin ? c.first_order_date || null : undefined,
    lastOrder: admin ? c.last_order_date || null : undefined,
    status: admin ? c.account_status || null : undefined,
    location: admin ? c.location || null : undefined,
  }));
}

// The account card for one customer (Super Admin), in the order of the course example.
export function accountCard(row, money) {
  if (!row || row.lifetimeNet === undefined) return null;
  return [
    ["Customer ID", row.label],
    ["Organization", row.orgName],
    ["Full name", "Restricted"],
    ["Phone number", "Restricted"],
    ["Email address", "Restricted"],
    ["Location", row.location || "Not sent by the store"],
    ["Account status", row.status || "Unknown"],
    ["First order", row.firstOrder || "Unknown"],
    ["Total orders", row.lifetimeOrders == null ? "0" : String(row.lifetimeOrders)],
    ["Lifetime spending", money(row.lifetimeNet)],
  ];
}

// A count that the database withheld (a group of fewer than five customers) reads "Fewer than 5", never 0.
export const groupCount = (n, suppressed) => (suppressed || n == null ? "Fewer than 5" : String(n));

export function coverageNotes(result) {
  const orgs = result?.organizations || [];
  const none = orgs.filter((o) => !o.sends_customer_key).map((o) => o.org_name);
  const thin = orgs.filter((o) => o.sends_customer_key && Number(o.customers || 0) > 0 && Number(o.customers) < (result?.min_group || 5));
  const notes = [];
  if (none.length) {
    notes.push(`${listText(none)} ${none.length === 1 ? "sends" : "send"} no customer key yet, so ${none.length === 1 ? "its" : "their"} sales count as walk-in or unknown and ${none.length === 1 ? "it has" : "they have"} no top customers.`);
  }
  if (thin.length) {
    notes.push(`${listText(thin.map((o) => o.org_name))} had fewer than ${result?.min_group || 5} identified customers in this period, so ${thin.length === 1 ? "its" : "their"} customers are counted but not listed.`);
  }
  return notes;
}

export function listText(items) {
  if (items.length <= 1) return items.join("");
  return `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}`;
}

// ---------------------------------------------------------------- demo answer (browser-only practice data)
// Fictional customers in the exact shape api.top_customers_v1 returns for the given role. Deterministic per period.
const DEMO_ORGS = [
  { org_code: "PSG", org_name: "ProGear Sports", customers: 60, keyed: true },
  { org_code: "KPOP", org_name: "KpopHAVEN PH", customers: 0, keyed: false },
  { org_code: "ZPU", org_name: "ZPU Computers PH", customers: 40, keyed: true },
];
const DEMO_PLACES = [
  ["Bacolod City", "Negros Occidental"],
  ["Iloilo City", "Iloilo"],
  ["Cebu City", "Cebu"],
  ["Quezon City", "Metro Manila"],
];

function seeded(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function demoTopCustomers({ role = "executive", from, to, orgCode = "ALL", limit = 10 }) {
  const rnd = seeded(Number(String(from || "").replace(/-/g, "")) ^ Number(String(to || "").replace(/-/g, "")));
  const days = Math.max(1, Math.round((Date.parse(to) - Date.parse(from)) / 86400000) + 1);
  const scale = Math.min(1, days / 30);
  const orgs = DEMO_ORGS.filter((o) => orgCode === "ALL" || o.org_code === orgCode);
  const custs = [];
  for (const o of orgs) {
    for (let i = 0; i < Math.round(o.customers * Math.max(0.3, scale)); i += 1) {
      const orders = 1 + Math.floor(rnd() * rnd() * 6);
      const net = Math.round((300 + rnd() * rnd() * 30000) * orders) / 1;
      const hex = Math.floor(rnd() * 0xffffffffff).toString(16).toUpperCase().padStart(10, "0");
      const place = DEMO_PLACES[Math.floor(rnd() * DEMO_PLACES.length)];
      custs.push({ org: o, orders, net, id: `${o.org_code}-CUS-${hex}`, place, first: `20${24 + Math.floor(rnd() * 3)}-0${1 + Math.floor(rnd() * 9)}-1${Math.floor(rnd() * 9)}` });
    }
  }
  custs.sort((a, b) => b.net - a.net || b.orders - a.orders);
  const total = custs.reduce((s, c) => s + c.net, 0);
  const top = custs.slice(0, Math.max(1, Math.min(50, limit)));
  const admin = role === "super_admin";
  const share = (v) => (total > 0 ? Math.round((10000 * v) / total) / 100 : null);
  const bands = [
    ["Under ₱1,000", 0, 1000],
    ["₱1,000 to ₱4,999", 1000, 5000],
    ["₱5,000 to ₱19,999", 5000, 20000],
    ["₱20,000 to ₱99,999", 20000, 100000],
    ["₱100,000 or more", 100000, Infinity],
  ].map(([band, lo, hi]) => {
    const inBand = custs.filter((c) => c.net >= lo && c.net < hi);
    const n = inBand.length;
    return { band, customers: n === 0 || n >= 5 ? n : null, net_sales_php: n >= 5 ? inBand.reduce((s, c) => s + c.net, 0) : null, suppressed: n > 0 && n < 5 };
  });
  const years = {};
  for (const c of custs) years[c.first.slice(0, 4)] = (years[c.first.slice(0, 4)] || 0) + 1;
  const places = {};
  for (const c of custs) places[c.place.join("|")] = (places[c.place.join("|")] || 0) + 1;
  return {
    role: admin ? "super_admin" : "executive",
    from,
    to,
    limit,
    min_group: 5,
    demo: true,
    summary: {
      customers: custs.length,
      repeat_customers: custs.filter((c) => c.orders >= 2).length,
      repeat_rate_pct: custs.length ? Math.round((1000 * custs.filter((c) => c.orders >= 2).length) / custs.length) / 10 : null,
      identified_net_sales_php: total,
      avg_spend_per_customer_php: custs.length ? Math.round((100 * total) / custs.length) / 100 : null,
      top_net_sales_php: top.reduce((s, c) => s + c.net, 0),
      top_share_pct: total > 0 ? Math.round((1000 * top.reduce((s, c) => s + c.net, 0)) / total) / 10 : null,
    },
    organizations: orgs.map((o) => {
      const mine = custs.filter((c) => c.org === o);
      const idNet = mine.reduce((s, c) => s + c.net, 0);
      const net = Math.round(idNet * (o.keyed ? 1.15 : 1) + (o.keyed ? 0 : 250000 * scale));
      return {
        org_code: o.org_code,
        org_name: o.org_name,
        net_sales_php: net,
        identified_net_sales_php: idNet,
        identified_share_pct: net > 0 ? Math.round((1000 * idNet) / net) / 10 : null,
        customers: mine.length,
        sends_customer_key: o.keyed,
      };
    }),
    top: top.map((c, i) => {
      const base = {
        rank: i + 1,
        org_code: c.org.org_code,
        org_name: c.org.org_name,
        net_sales_php: c.net,
        orders: c.orders,
        avg_order_php: Math.round((100 * c.net) / c.orders) / 100,
        share_pct: share(c.net),
      };
      if (!admin) return { ...base, label: `Customer ${i + 1}` };
      return {
        ...base,
        customer_id: c.id,
        lifetime_orders: c.orders + 2,
        lifetime_net_sales_php: Math.round(c.net * 1.6),
        first_order_date: c.first,
        last_order_date: to,
        account_status: "Active",
        location: `${c.place[0]}, ${c.place[1]}`,
      };
    }),
    spend_bands: bands,
    first_order_years: Object.entries(years)
      .sort()
      .map(([y, n]) => ({ first_order_year: Number(y), customers: n >= 5 ? n : null, suppressed: n < 5 })),
    activity: { active: custs.length, inactive: 0, rule: `Active: a completed order in the 90 days up to ${to}.` },
    places: Object.entries(places)
      .filter(([, n]) => n >= 5)
      .sort((a, b) => b[1] - a[1])
      .map(([k, n]) => ({ city: k.split("|")[0], province: k.split("|")[1], customers: n })),
  };
}
