// DEMO DATA ONLY. A made-up sales dataset and a copy of api.olap's rules (migration 28) that runs in the browser,
// so the OLAP Explorer can be reviewed and rehearsed before the warehouse and the reporting layer are applied live
// (decisions D23, D24). The screen labels every demo result as made up. Nothing here is ever sent anywhere.
//
// scripts/test_olap_explorer.mjs proves that runDemoOlap returns the same rows as the real api.olap when both read the
// same lines, so what the demo shows is how the real function behaves.

const ORGS = [
  {
    code: "PSG",
    department: "Sports",
    costShare: 0.8, // A1: some ProSportsGear lines arrive without cost
    perDay: 22,
    catalog: [
      ["Footwear", "Running Shoes", "Nike", "Pegasus Road Runner", 5995, 3600],
      ["Footwear", "Running Shoes", "Adidas", "Adizero Tempo", 6495, 3900],
      ["Footwear", "Court Shoes", "Yonex", "Power Cushion Court", 4295, 2500],
      ["Apparel", "Jerseys", "Nike", "Team Jersey Home", 1895, 900],
      ["Apparel", "Shorts", "Adidas", "Training Shorts", 1295, 600],
      ["Equipment", "Basketballs", "Molten", "BG4500 Basketball", 3495, 2100],
      ["Equipment", "Basketballs", "Molten", "BG3800 Basketball", 2295, 1400],
      ["Equipment", "Rackets", "Yonex", "Astrox 22 Racket", 3995, 2300],
      ["Equipment", "Rackets", "Yonex", "Nanoflare 001 Racket", 2595, 1500],
      ["Unmapped", "Unknown", "Unknown", "Gift Wrap Service", 95, 20],
    ],
  },
  {
    code: "KPOP",
    department: "K-pop Merchandise",
    costShare: 0, // A1: KpopHAVEN records no cost at all
    perDay: 26,
    catalog: [
      ["Albums", "Standard Albums", "HYBE", "Seventeen Album Standard", 1150, null],
      ["Albums", "Standard Albums", "SM Entertainment", "NCT Album Standard", 1090, null],
      ["Albums", "Limited Albums", "JYP Entertainment", "Stray Kids Limited Album", 1890, null],
      ["Albums", "Limited Albums", "YG Entertainment", "Treasure Limited Album", 1750, null],
      ["Lightsticks", "Official Lightsticks", "HYBE", "Carat Bong v3", 3290, null],
      ["Lightsticks", "Official Lightsticks", "JYP Entertainment", "Nachimbong Lightstick", 3150, null],
      ["Photocards", "Photocard Sets", "SM Entertainment", "Aespa Photocard Set", 450, null],
      ["Photocards", "Photocard Sets", "YG Entertainment", "Blackpink Photocard Set", 520, null],
    ],
  },
  {
    code: "ZPU",
    department: "Computers and Electronics",
    costShare: 1,
    perDay: 9,
    catalog: [
      ["Laptops", "Gaming Laptops", "ASUS", "ROG Strix G16", 89995, 72000],
      ["Laptops", "Gaming Laptops", "Lenovo", "Legion 5 Gen 9", 84995, 69000],
      ["Laptops", "Office Laptops", "Acer", "Aspire 5 Slim", 32995, 26500],
      ["Components", "Graphics Cards", "ASUS", "Dual RTX 4060", 19995, 16200],
      ["Components", "Memory", "Kingston", "Fury Beast 16GB DDR5", 3495, 2600],
      ["Peripherals", "Keyboards", "Logitech", "G413 TKL Keyboard", 3290, 2300],
      ["Peripherals", "Mice", "Logitech", "G304 Wireless Mouse", 1795, 1150],
    ],
  },
];

const CITIES = [
  ["Western Visayas", "Negros Occidental", "Bacolod City", 0.42],
  ["Western Visayas", "Negros Occidental", "Silay City", 0.08],
  ["Western Visayas", "Negros Occidental", "Talisay City", 0.08],
  ["Western Visayas", "Iloilo", "Iloilo City", 0.14],
  ["NCR", "Metro Manila", "Quezon City", 0.12],
  ["NCR", "Metro Manila", "Makati City", 0.08],
  ["Central Visayas", "Cebu", "Cebu City", 0.08],
];

function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const addDays = (iso, n) => {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

// One Completed sale line per element, shaped like reporting.v_olap_sales. Money is in centavos (integers) so sums
// are exact; runDemoOlap returns pesos.
export function generateDemoLines({ endDate, days = 365, seed = 20261214 } = {}) {
  const rnd = mulberry32(seed);
  const pick = (arr) => arr[Math.floor(rnd() * arr.length)];
  const weighted = (arr, wIndex) => {
    let x = rnd();
    for (const item of arr) {
      x -= item[wIndex];
      if (x <= 0) return item;
    }
    return arr[arr.length - 1];
  };
  const lines = [];
  const start = addDays(endDate, -(days - 1));
  for (const org of ORGS) {
    let orderNo = 0;
    for (let i = 0; i < days; i += 1) {
      const day = addDays(start, i);
      const dt = new Date(`${day}T00:00:00Z`);
      const weekend = [0, 6].includes(dt.getUTCDay());
      const december = dt.getUTCMonth() === 11;
      const n = Math.round(org.perDay * (0.7 + rnd() * 0.6) * (weekend ? 1.25 : 1) * (december ? 1.35 : 1));
      const [y, m] = day.split("-");
      const quarter = `${y}-Q${Math.floor((Number(m) - 1) / 3) + 1}`;
      for (let o = 0; o < n; o += 1) {
        orderNo += 1;
        const r = rnd();
        const channel = r < 0.03 ? ["Unmapped", "Unmapped"] : r < 0.48 ? ["Walk-in", "Store"] : r < 0.85 ? ["Online", "Website"] : ["Online", "Facebook Shop"];
        const loc = channel[0] === "Walk-in" ? CITIES[0] : weighted(CITIES, 3);
        const payment =
          channel[0] === "Walk-in" ? pick(["Cash", "Cash", "GCash", "Card"]) : channel[0] === "Unmapped" ? "Unknown" : pick(["GCash", "GCash", "Card", "Bank Transfer", "Cash on Delivery"]);
        const nLines = 1 + Math.floor(rnd() * rnd() * 3.2);
        const used = new Set();
        for (let l = 0; l < nLines; l += 1) {
          const item = pick(org.catalog);
          if (used.has(item[3])) continue;
          used.add(item[3]);
          const [category, subcategory, brand, product, price, cost] = item;
          const qty = 1 + (rnd() < 0.25 ? 1 : 0) + (rnd() < 0.06 ? 1 : 0);
          const gross = price * 100 * qty;
          const discount = rnd() < 0.15 ? Math.round(gross * (0.05 + Math.floor(rnd() * 3) * 0.05)) : 0;
          const net = gross - discount;
          const tax = Math.round(net * 0.12);
          const shipping = l === 0 && channel[0] === "Online" ? 15000 : 0;
          const hasCost = cost != null && rnd() < org.costShare;
          const unitCost = hasCost ? cost * 100 : null;
          const cogs = hasCost ? unitCost * qty : null;
          lines.push({
            organization: org.code,
            department: category === "Unmapped" ? "Unmapped" : org.department,
            category: category === "Unmapped" ? "Unmapped" : category,
            subcategory,
            brand,
            product,
            channel: channel[0],
            platform: channel[1],
            year: y,
            quarter,
            month: `${y}-${m}`,
            day,
            region: loc[0],
            province: loc[1],
            city: loc[2],
            payment_method: payment,
            full_date: day,
            source_order_id: `${org.code}-${String(orderNo).padStart(6, "0")}`,
            quantity: qty,
            unit_cost: unitCost,
            gross,
            discount,
            net,
            tax,
            shipping,
            total: net + tax + shipping,
            cogs,
            gross_profit: hasCost ? net - cogs : null,
          });
        }
      }
    }
  }
  return lines;
}

// ---------------------------------------------------------------- api.olap, same rules, in the browser
const DIMS = ["organization", "department", "category", "subcategory", "brand", "product", "channel", "platform", "year",
  "quarter", "month", "day", "region", "province", "city", "payment_method"];
const MEASURE_NAMES = ["net_sales", "gross_sales", "discounts", "taxes", "shipping", "total_collected", "cogs", "gross_profit",
  "gross_margin_pct", "cost_coverage_pct", "units", "orders", "lines", "avg_order_value"];

class OlapError extends Error {
  constructor(code, sqlstate = "PT400") {
    super(code);
    this.code = sqlstate;
  }
}

// PostgreSQL round(numeric, n): half away from zero.
function pgRound(x, digits) {
  if (x == null) return null;
  const f = 10 ** digits;
  const v = Math.abs(x) * f;
  return (Math.sign(x) * Math.round(v + 1e-9)) / f;
}

function aggregate(rows, measures) {
  let any = false;
  const s = { gross: null, discount: null, net: null, tax: null, shipping: null, total: null, cogs: null, gp: null, qty: null };
  let netCosted = null;
  const orders = new Set();
  const add = (k, v) => {
    if (v == null) return;
    s[k] = (s[k] ?? 0) + v;
  };
  for (const r of rows) {
    any = true;
    add("gross", r.gross);
    add("discount", r.discount);
    add("net", r.net);
    add("tax", r.tax);
    add("shipping", r.shipping);
    add("total", r.total);
    add("cogs", r.cogs);
    add("gp", r.gross_profit);
    add("qty", r.quantity);
    if (r.unit_cost != null && r.net != null) netCosted = (netCosted ?? 0) + r.net;
    orders.add(`${r.organization}|${r.source_order_id}`);
  }
  const peso = (c) => (c == null ? null : c / 100);
  const out = {};
  for (const m of measures) {
    switch (m) {
      case "net_sales": out[m] = peso(s.net); break;
      case "gross_sales": out[m] = peso(s.gross); break;
      case "discounts": out[m] = peso(s.discount); break;
      case "taxes": out[m] = peso(s.tax); break;
      case "shipping": out[m] = peso(s.shipping); break;
      case "total_collected": out[m] = peso(s.total); break;
      case "cogs": out[m] = peso(s.cogs); break;
      case "gross_profit": out[m] = peso(s.gp); break;
      case "gross_margin_pct":
        out[m] = s.gp == null || !netCosted ? null : pgRound((100 * s.gp) / netCosted, 2);
        break;
      case "cost_coverage_pct":
        out[m] = !s.net ? null : pgRound((100 * (netCosted ?? 0)) / s.net, 1);
        break;
      case "units": out[m] = s.qty; break;
      case "orders": out[m] = orders.size; break;
      case "lines": out[m] = rows.length; break;
      case "avg_order_value": out[m] = !orders.size || s.net == null ? null : pgRound(s.net / 100 / orders.size, 2); break;
      default: break;
    }
  }
  return { any, out };
}

function groupingSets(dims, mode) {
  if (mode === "group") return [dims];
  if (mode === "rollup") return dims.map((_, i) => dims.slice(0, dims.length - i)).concat([[]]);
  const sets = [];
  for (let mask = (1 << dims.length) - 1; mask >= 0; mask -= 1) sets.push(dims.filter((_, i) => mask & (1 << (dims.length - 1 - i))));
  return sets;
}

const cmp = (a, b) => (a === b ? 0 : a == null ? 1 : b == null ? -1 : a < b ? -1 : 1);

export function runDemoOlap(lines, { p_dimensions, p_measures, p_mode, p_date_from, p_date_to, p_filters = {}, p_limit = 1000 }) {
  // same checks, same order, same codes as migration 28
  if (!["group", "rollup", "cube"].includes(p_mode)) throw new OlapError("BAD_MODE");
  if (!Array.isArray(p_dimensions) || p_dimensions.length > 6) throw new OlapError("BAD_DIMENSIONS");
  if (!Array.isArray(p_measures) || p_measures.length < 1 || p_measures.length > 14) throw new OlapError("BAD_MEASURES");
  if (new Set(p_dimensions).size !== p_dimensions.length || new Set(p_measures).size !== p_measures.length) throw new OlapError("DUPLICATE_NAME");
  for (const d of p_dimensions) if (!DIMS.includes(d)) throw new OlapError("UNKNOWN_DIMENSION");
  for (const m of p_measures) if (!MEASURE_NAMES.includes(m)) throw new OlapError("UNKNOWN_MEASURE");
  const span = (Date.parse(p_date_to) - Date.parse(p_date_from)) / 86400000;
  if (!p_date_from || !p_date_to || !(span >= 0) || span > 1830) throw new OlapError("BAD_DATE_RANGE");
  if (!Number.isInteger(p_limit) || p_limit < 1 || p_limit > 5000) throw new OlapError("BAD_LIMIT");
  if (p_filters == null || typeof p_filters !== "object" || Array.isArray(p_filters)) throw new OlapError("BAD_FILTERS");
  const filters = Object.entries(p_filters);
  for (const [k, v] of filters) {
    if (!DIMS.includes(k)) throw new OlapError("UNKNOWN_FILTER_DIMENSION");
    if (!Array.isArray(v) || v.length < 1 || v.length > 200) throw new OlapError("BAD_FILTER_VALUES");
  }
  const sets = filters.map(([k, v]) => [k, new Set(v.map(String))]);
  const rows = lines.filter(
    (r) => r.full_date >= p_date_from && r.full_date <= p_date_to && sets.every(([k, s]) => r[k] != null && s.has(String(r[k])))
  );

  const out = [];
  if (p_dimensions.length === 0) {
    out.push(aggregate(rows, p_measures).out); // SQL without GROUP BY: always one row
  } else {
    for (const set of groupingSets(p_dimensions, p_mode)) {
      const groups = new Map();
      for (const r of rows) {
        const key = JSON.stringify(set.map((d) => r[d] ?? null));
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(r);
      }
      if (set.length === 0 && groups.size === 0 && p_mode !== "group") groups.set("[]", []); // () set on empty input
      for (const [key, grp] of groups) {
        const vals = JSON.parse(key);
        const row = {};
        for (const d of p_dimensions) {
          const i = set.indexOf(d);
          row[d] = i === -1 ? null : vals[i];
          if (p_mode !== "group") row[`${d}_is_total`] = i === -1;
        }
        Object.assign(row, aggregate(grp, p_measures).out);
        out.push(row);
      }
    }
    out.sort((a, b) => {
      for (const d of p_dimensions) {
        const c = cmp(a[d], b[d]);
        if (c) return c;
      }
      return 0;
    });
  }
  const truncated = out.length > p_limit;
  const result = truncated ? out.slice(0, p_limit) : out;
  return {
    mode: p_mode,
    dimensions: p_dimensions,
    measures: p_measures,
    date_from: p_date_from,
    date_to: p_date_to,
    truncated,
    row_count: result.length,
    rows: result,
  };
}

// The demo dataset's own span, so the screen can default to it.
export function demoSpan(lines) {
  let min = null;
  let max = null;
  for (const r of lines) {
    if (min == null || r.full_date < min) min = r.full_date;
    if (max == null || r.full_date > max) max = r.full_date;
  }
  return { from: min, to: max };
}

// ---------------------------------------------------------------- stock coverage (migration 34), same rules
export const DEMO_ORG_CODES = ORGS.map((o) => o.code);

// Made-up stock snapshots shaped like reporting.v_stock_coverage: one row per product at its organization's latest
// snapshot. Each organization sends on its own day, as real adapters do, and units sold in the 30 days up to that day
// come from the demo sales lines, so days of inventory follows from the same made-up sales.
export function generateDemoStock(lines, { endDate, seed = 20261215 } = {}) {
  const rnd = mulberry32(seed);
  const lag = { PSG: 0, KPOP: 1, ZPU: 2 };
  const stock = [];
  let key = 0;
  ORGS.forEach((org, orgIndex) => {
    const snapshot = addDays(endDate, -(lag[org.code] ?? 0));
    const from = addDays(snapshot, -29);
    const sold = new Map();
    for (const l of lines) {
      if (l.organization === org.code && l.full_date >= from && l.full_date <= snapshot) sold.set(l.product, (sold.get(l.product) || 0) + l.quantity);
    }
    org.catalog.forEach(([category, , , product], i) => {
      key += 1;
      const units = sold.get(product) || 0;
      const reorder = i % 5 === 4 ? null : Math.max(2, Math.round((units / 30) * 7));
      const r = rnd();
      const onHand = r < 0.1 ? 0 : r < 0.3 && reorder != null ? Math.floor(rnd() * (reorder + 1)) : Math.round(units * (0.5 + rnd() * 2.5)) + 1;
      stock.push({
        org_key: orgIndex + 1,
        organization: org.code,
        category: category === "Unmapped" ? "Unmapped" : category,
        product_key: key,
        product,
        sku: `${org.code}-${String(i + 1).padStart(3, "0")}`,
        quantity_on_hand: onHand,
        reorder_level: reorder,
        stock_status: onHand <= 0 ? "Out of stock" : reorder != null && onHand <= reorder ? "Low stock" : "In stock",
        units_sold_30d: units,
        snapshot_date: snapshot,
      });
    });
  });
  return stock;
}

// Days of inventory of a group: sum(on hand) / (sum(units sold in 30 days) / 30), 1 decimal; empty when nothing sold.
const daysOfInventory = (onHand, units) => (units > 0 ? pgRound((onHand * 30) / units, 1) : null);

function coverageOf(rows) {
  let onHand = null;
  let units = null;
  let out = 0;
  let low = 0;
  let first = null;
  let last = null;
  for (const r of rows) {
    onHand = (onHand ?? 0) + r.quantity_on_hand;
    units = (units ?? 0) + r.units_sold_30d;
    if (r.stock_status === "Out of stock") out += 1;
    if (r.stock_status === "Low stock") low += 1;
    if (first == null || r.snapshot_date < first) first = r.snapshot_date;
    if (last == null || r.snapshot_date > last) last = r.snapshot_date;
  }
  return { products: rows.length, on_hand: onHand, units_sold_30d: units, days_of_inventory: units == null ? null : daysOfInventory(onHand, units), out_of_stock: out, low_stock: low, first, last };
}

// api.stock_coverage (migration 34), in the browser, for the demo data.
export function runDemoStockCoverage(stock, { p_level, p_filters = {}, p_limit = 1000 }) {
  if (!["organization", "category", "product"].includes(p_level)) throw new OlapError("BAD_LEVEL");
  if (!Number.isInteger(p_limit) || p_limit < 1 || p_limit > 5000) throw new OlapError("BAD_LIMIT");
  if (p_filters == null || typeof p_filters !== "object" || Array.isArray(p_filters)) throw new OlapError("BAD_FILTERS");
  for (const [k, v] of Object.entries(p_filters)) {
    if (!["organization", "category"].includes(k)) throw new OlapError("UNKNOWN_FILTER_DIMENSION");
    if (!Array.isArray(v) || v.length < 1 || v.length > 200) throw new OlapError("BAD_FILTER_VALUES");
  }
  const orgs = p_filters.organization ? new Set(p_filters.organization.map(String)) : null;
  const cats = p_filters.category ? new Set(p_filters.category.map(String)) : null;
  const base = stock.filter((r) => (!orgs || orgs.has(r.organization)) && (!cats || (r.category != null && cats.has(r.category))));

  const groups = new Map();
  for (const r of base) {
    const k = JSON.stringify([r.organization, p_level !== "organization" ? r.category : null, p_level === "product" ? r.product_key : null]);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(r);
  }
  const maxOf = (rows, f) => rows.reduce((m, r) => (r[f] != null && (m == null || r[f] > m) ? r[f] : m), null);
  const rows = [...groups.entries()].map(([k, grp]) => {
    const [organization, category, productKey] = JSON.parse(k);
    const c = coverageOf(grp);
    const row = {
      organization,
      category,
      product: p_level === "product" ? maxOf(grp, "product") : null,
      sku: p_level === "product" ? maxOf(grp, "sku") : null,
      products: c.products,
      on_hand: c.on_hand,
      units_sold_30d: c.units_sold_30d,
      days_of_inventory: c.days_of_inventory,
      out_of_stock: c.out_of_stock,
      low_stock: c.low_stock,
      snapshot_date: c.last,
    };
    if (p_level === "product") row.product_key = productKey;
    return row;
  });
  rows.sort((a, b) => cmp(a.organization, b.organization) || cmp(a.category, b.category) || cmp(a.product, b.product) || cmp(a.product_key, b.product_key));
  const truncated = rows.length > p_limit;
  const shown = truncated ? rows.slice(0, p_limit) : rows;
  const t = coverageOf(base);
  return {
    level: p_level,
    filters: p_filters,
    truncated,
    row_count: shown.length,
    rows: shown,
    total: {
      products: t.products,
      on_hand: t.on_hand,
      units_sold_30d: t.units_sold_30d,
      days_of_inventory: t.days_of_inventory,
      out_of_stock: t.out_of_stock,
      low_stock: t.low_stock,
      first_snapshot_date: t.first,
      last_snapshot_date: t.last,
    },
  };
}
