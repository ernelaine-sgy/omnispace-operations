// OLAP Explorer helpers (System Documentation 4.5, 5.1, 5.2, 18.7, 20.7, 21.6; amendment A1).
//
// The database function api.olap (migration 28) is the authority: it holds the allow-list of dimension and
// measure names, binds every filter value, and computes every total. This file only:
//   - names what the screen may ask for (the same lists, so the pickers never offer a name the database refuses),
//   - builds the request, moves along the hierarchies for drill-down and roll-up,
//   - lays out the rows the database returned (table, pivot, chart, CSV).
// No total or ratio is ever computed here from child rows (21.6): subtotals come from the database's rollup/cube.

export const DIMENSIONS = [
  { key: "organization", label: "Organization", group: "Organization" },
  { key: "department", label: "Department", group: "Product" },
  { key: "category", label: "Category", group: "Product" },
  { key: "subcategory", label: "Subcategory", group: "Product" },
  { key: "brand", label: "Brand", group: "Product" },
  { key: "product", label: "Product", group: "Product" },
  { key: "channel", label: "Channel type", group: "Channel" },
  { key: "platform", label: "Platform", group: "Channel" },
  { key: "year", label: "Year", group: "Time" },
  { key: "quarter", label: "Quarter", group: "Time" },
  { key: "month", label: "Month", group: "Time" },
  { key: "day", label: "Day", group: "Time" },
  { key: "region", label: "Region", group: "Location" },
  { key: "province", label: "Province", group: "Location" },
  { key: "city", label: "City", group: "Location" },
  { key: "payment_method", label: "Payment method", group: "Payment" },
];

// format: money (PHP), int, pct (the database already multiplies by 100). cost: amendment A1 applies.
export const MEASURES = [
  { key: "net_sales", label: "Net sales", format: "money" },
  { key: "gross_sales", label: "Gross sales", format: "money" },
  { key: "discounts", label: "Discounts", format: "money" },
  { key: "taxes", label: "Taxes", format: "money" },
  { key: "shipping", label: "Shipping", format: "money" },
  { key: "total_collected", label: "Total collected", format: "money" },
  { key: "cogs", label: "Cost of goods sold", format: "money", cost: true },
  { key: "gross_profit", label: "Gross profit", format: "money", cost: true },
  { key: "gross_margin_pct", label: "Gross margin", format: "pct", cost: true },
  { key: "cost_coverage_pct", label: "Cost coverage", format: "pct" },
  { key: "units", label: "Units", format: "int" },
  { key: "orders", label: "Orders", format: "int" },
  { key: "lines", label: "Sale lines", format: "int" },
  { key: "avg_order_value", label: "Average order value", format: "money" },
];

// 18.7: roll-up goes toward the first entry, drill-down toward the last. Organization rolls up to the company
// (no organization dimension at all). Brand and payment method have no hierarchy.
export const HIERARCHIES = [
  ["year", "quarter", "month", "day"],
  ["department", "category", "subcategory", "product"],
  ["region", "province", "city"],
  ["channel", "platform"],
];

export const MODES = [
  { key: "group", label: "Group", hint: "One row per combination (also drill-down, slice, dice)" },
  { key: "rollup", label: "Roll-up", hint: "Subtotals up the chosen order, and a grand total" },
  { key: "cube", label: "Cube", hint: "Every subtotal combination" },
];

// Limits enforced by api.olap; checked here too so the user gets a plain message before a round trip.
export const LIMITS = { dimensions: 6, measures: 14, days: 1830, rows: 5000, filterValues: 200, csvRows: 20000 };
export const PIVOT_MAX_DIMENSIONS = 3;

const DIM_BY_KEY = Object.fromEntries(DIMENSIONS.map((d) => [d.key, d]));
const MEASURE_BY_KEY = Object.fromEntries(MEASURES.map((m) => [m.key, m]));

export const dimLabel = (key) => DIM_BY_KEY[key]?.label || key;
export const measureLabel = (key) => MEASURE_BY_KEY[key]?.label || key;
export const measureInfo = (key) => MEASURE_BY_KEY[key] || { key, label: key, format: "money" };
export const isDimension = (key) => Boolean(DIM_BY_KEY[key]);
export const isMeasure = (key) => Boolean(MEASURE_BY_KEY[key]);

export function hierarchyOf(dim) {
  return HIERARCHIES.find((h) => h.includes(dim)) || null;
}
export function nextLevel(dim) {
  const h = hierarchyOf(dim);
  if (!h) return null;
  const i = h.indexOf(dim);
  return i < h.length - 1 ? h[i + 1] : null;
}
export function parentLevel(dim) {
  const h = hierarchyOf(dim);
  if (!h) return null;
  const i = h.indexOf(dim);
  return i > 0 ? h[i - 1] : null;
}
// Finer levels of the same hierarchy (city and province are below region).
export function levelsBelow(dim) {
  const h = hierarchyOf(dim);
  return h ? h.slice(h.indexOf(dim) + 1) : [];
}

// A1: when a cost measure is asked for, cost coverage travels with it so the screen can say how much was costed.
export function withCoverage(measures) {
  const anyCost = measures.some((m) => MEASURE_BY_KEY[m]?.cost);
  return anyCost && !measures.includes("cost_coverage_pct") ? [...measures, "cost_coverage_pct"] : [...measures];
}

// ---------------------------------------------------------------- dates (Asia/Manila, FR-31)
export function manilaToday(now = new Date()) {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Manila" }).format(now); // YYYY-MM-DD
}
export function addDays(iso, n) {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
export function daysBetween(fromIso, toIso) {
  return Math.round((Date.parse(`${toIso}T00:00:00Z`) - Date.parse(`${fromIso}T00:00:00Z`)) / 86400000);
}
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const validIso = (s) => typeof s === "string" && ISO_DATE.test(s) && !Number.isNaN(Date.parse(`${s}T00:00:00Z`));

// ---------------------------------------------------------------- filters (slice and dice)
// filters: { dimension: [value, ...] }. An empty list means "do not filter" and is never sent (5.2: an empty IN list
// is invalid SQL, and api.olap refuses it). Changing a parent level resets its children (5.2 cascading filters).
export function setFilter(filters, dim, values) {
  const next = { ...filters };
  const clean = [...new Set((values || []).filter((v) => typeof v === "string"))];
  const changed = JSON.stringify(next[dim] || []) !== JSON.stringify(clean);
  if (clean.length === 0) delete next[dim];
  else next[dim] = clean;
  if (changed) for (const child of levelsBelow(dim)) delete next[child];
  return next;
}

export function describeFilter(dim, values) {
  if (values.length === 1) return `${dimLabel(dim)} = ${values[0]}`;
  if (values.length <= 3) return `${dimLabel(dim)} in ${values.join(", ")}`;
  return `${dimLabel(dim)} in ${values.length} values`;
}

// ---------------------------------------------------------------- the request
// state: { dimensions, measures, mode, dateFrom, dateTo, filters, limit }
export function validateState(s) {
  const problems = [];
  if (!s.measures.length) problems.push("Pick at least one measure.");
  if (s.dimensions.length > LIMITS.dimensions) problems.push(`Use at most ${LIMITS.dimensions} dimensions.`);
  if (new Set(s.dimensions).size !== s.dimensions.length) problems.push("A dimension is listed twice.");
  if (s.dimensions.some((d) => !isDimension(d))) problems.push("Unknown dimension.");
  if (s.measures.some((m) => !isMeasure(m))) problems.push("Unknown measure.");
  if (!validIso(s.dateFrom) || !validIso(s.dateTo)) problems.push("Pick a start and an end date.");
  else if (s.dateTo < s.dateFrom) problems.push("The end date is before the start date.");
  else if (daysBetween(s.dateFrom, s.dateTo) > LIMITS.days) problems.push("The date range can be at most 5 years.");
  for (const [k, v] of Object.entries(s.filters || {})) {
    if (!isDimension(k)) problems.push("Unknown filter.");
    else if (v.length > LIMITS.filterValues) problems.push(`A filter can hold at most ${LIMITS.filterValues} values.`);
  }
  return problems;
}

export function buildRequest(s, overrides = {}) {
  const st = { ...s, ...overrides };
  const filters = {};
  for (const [k, v] of Object.entries(st.filters || {})) if (v && v.length) filters[k] = v;
  return {
    p_dimensions: [...st.dimensions],
    p_measures: withCoverage(st.measures),
    p_mode: st.mode,
    p_date_from: st.dateFrom,
    p_date_to: st.dateTo,
    p_filters: filters,
    p_limit: st.limit || 1000,
  };
}

// The pivot always asks for CUBE so every row, column and grand total comes from the database (21.6).
export function buildPivotRequest(s, rowDims, colDim) {
  return buildRequest(s, { dimensions: [...rowDims, colDim], mode: "cube", limit: LIMITS.rows });
}

// Distinct values of one dimension, for the filter picker (other filters still apply, so values cascade).
export function buildValuesRequest(s, dim) {
  const { [dim]: _own, ...others } = s.filters || {};
  for (const child of levelsBelow(dim)) delete others[child];
  return buildRequest(s, {
    dimensions: [dim],
    measures: ["net_sales"],
    mode: "group",
    filters: others,
    limit: LIMITS.filterValues,
  });
}

// ---------------------------------------------------------------- drill-down and roll-up (FR-21, FR-22)
// Drill on a value: fix that value (slice) and move the dimension one level down. Returns null when there is no
// finer level or the value is blank (a blank cannot be selected as a filter value).
export function drillDown(s, dim, value) {
  const finer = nextLevel(dim);
  if (!finer || value == null) return null;
  const dims = s.dimensions.includes(finer)
    ? s.dimensions.filter((d) => d !== dim)
    : s.dimensions.map((d) => (d === dim ? finer : d));
  return { ...s, dimensions: dims, filters: setFilter(s.filters, dim, [value]) };
}

// Company to organization: with no organization dimension, the first drill adds it.
export function drillFromCompany(s) {
  if (s.dimensions.includes("organization") || s.dimensions.length >= LIMITS.dimensions) return null;
  return { ...s, dimensions: ["organization", ...s.dimensions] };
}

// One level up the hierarchy: the dimension is replaced by its parent and its own filter is dropped.
// Organization rolls up to the company (the dimension is removed).
export function rollUp(s, dim) {
  const coarser = parentLevel(dim);
  const filters = { ...s.filters };
  delete filters[dim];
  if (dim === "organization") return { ...s, dimensions: s.dimensions.filter((d) => d !== dim), filters };
  if (!coarser) return null;
  const dims = s.dimensions.includes(coarser)
    ? s.dimensions.filter((d) => d !== dim)
    : s.dimensions.map((d) => (d === dim ? coarser : d));
  return { ...s, dimensions: dims, filters };
}
export const canRollUp = (dim) => dim === "organization" || Boolean(parentLevel(dim));

// ---------------------------------------------------------------- reading rows
// A cell in a rollup or cube result is one of: a real value, a real blank (NULL in the data), or a subtotal.
// GROUPING() decides which, never the NULL itself (5.2, FR-26).
export function cellKind(row, dim, mode) {
  if (mode !== "group" && row[`${dim}_is_total`] === true) return "total";
  return row[dim] == null ? "blank" : "value";
}
export function isSubtotalRow(row, dims, mode) {
  return mode !== "group" && dims.some((d) => row[`${d}_is_total`] === true);
}
export function isGrandTotalRow(row, dims, mode) {
  return mode !== "group" && dims.length > 0 && dims.every((d) => row[`${d}_is_total`] === true);
}
export function cellText(row, dim, mode) {
  const kind = cellKind(row, dim, mode);
  if (kind === "total") return `All ${dimLabel(dim).toLowerCase()}`;
  if (kind === "blank") return "(blank)";
  return String(row[dim]);
}

// ---------------------------------------------------------------- formatting
const pesoFmt = new Intl.NumberFormat("en-PH", { style: "currency", currency: "PHP", minimumFractionDigits: 2, maximumFractionDigits: 2 });
const pesoCompact = new Intl.NumberFormat("en-PH", { style: "currency", currency: "PHP", notation: "compact", maximumFractionDigits: 1 });
const intFmt = new Intl.NumberFormat("en-PH", { maximumFractionDigits: 0 });
const compactFmt = new Intl.NumberFormat("en-PH", { notation: "compact", maximumFractionDigits: 1 });

// A missing value is never shown as 0 (21.6, A1). A cost measure with no costed line reads "Not tracked".
export function formatMeasure(key, value, { compact = false } = {}) {
  const info = measureInfo(key);
  if (value == null || value === "") return info.cost ? "Not tracked" : "–";
  const n = Number(value);
  if (!Number.isFinite(n)) return String(value);
  if (info.format === "pct") return `${n.toFixed(key === "cost_coverage_pct" ? 1 : 2)}%`;
  if (info.format === "int") return compact ? compactFmt.format(n) : intFmt.format(n);
  return compact ? pesoCompact.format(n) : pesoFmt.format(n);
}

// ---------------------------------------------------------------- pivot (FR-25)
// From a CUBE result over [...rowDims, colDim]: rows are the row-dimension combinations with their roll-up
// subtotals and the grand total; columns are the column values plus a Total column. Every number is a database row.
function compareValues(a, b) {
  if (a === b) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return String(a).localeCompare(String(b), "en", { numeric: true });
}

export function buildPivot(result, rowDims, colDim, measure) {
  const rows = result?.rows || [];
  const colValues = [];
  const seenCols = new Set();
  const rowMap = new Map();
  for (const r of rows) {
    const flags = rowDims.map((d) => r[`${d}_is_total`] === true);
    // keep the roll-up pattern only: once a row dimension is a subtotal, every later one is too
    const firstTotal = flags.indexOf(true);
    if (firstTotal !== -1 && flags.slice(firstTotal).some((f) => !f)) continue;
    const colTotal = r[`${colDim}_is_total`] === true;
    const colKey = colTotal ? "__total__" : JSON.stringify(r[colDim] ?? null);
    if (!colTotal && !seenCols.has(colKey)) {
      seenCols.add(colKey);
      colValues.push(r[colDim] ?? null);
    }
    const rowKey = JSON.stringify(rowDims.map((d, i) => (flags[i] ? ["T"] : ["V", r[d] ?? null])));
    if (!rowMap.has(rowKey)) {
      rowMap.set(rowKey, {
        key: rowKey,
        labels: rowDims.map((d, i) => ({ dim: d, kind: flags[i] ? "total" : r[d] == null ? "blank" : "value", value: r[d] ?? null })),
        level: firstTotal === -1 ? rowDims.length : firstTotal, // number of fixed row dimensions
        cells: {},
      });
    }
    rowMap.get(rowKey).cells[colKey] = r[measure] ?? null;
  }
  colValues.sort(compareValues);
  const columns = [
    ...colValues.map((v) => ({ key: JSON.stringify(v), label: v == null ? "(blank)" : String(v), kind: v == null ? "blank" : "value" })),
    { key: "__total__", label: "Total", kind: "total" },
  ];
  const out = [...rowMap.values()];
  out.sort((a, b) => {
    for (let i = 0; i < rowDims.length; i += 1) {
      const la = a.labels[i];
      const lb = b.labels[i];
      if (la.kind === "total" && lb.kind === "total") continue;
      if (la.kind === "total") return 1; // a subtotal follows the rows it sums
      if (lb.kind === "total") return -1;
      const c = compareValues(la.value, lb.value);
      if (c !== 0) return c;
    }
    return 0;
  });
  return { columns, rows: out, rowDims, colDim, measure };
}

// ---------------------------------------------------------------- chart
// The chart shows the first measure for the detail rows (subtotals excluded), at most `max` bars, in result order.
export function chartSeries(result, dims, mode, measure, max = 24) {
  const rows = (result?.rows || []).filter((r) => !isSubtotalRow(r, dims, mode));
  const items = rows.map((r) => ({
    label: dims.length ? dims.map((d) => cellText(r, d, mode)).join(" · ") : "Company",
    value: r[measure] == null ? null : Number(r[measure]),
  }));
  return { items: items.slice(0, max), hidden: Math.max(0, items.length - max) };
}

// ---------------------------------------------------------------- CSV (FR-28: exactly what is on screen)
function csvCell(v) {
  if (v == null) return "";
  let s = String(v);
  // spreadsheet formula injection: a text cell must not start a formula
  if (typeof v === "string" && /^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}
// More than LIMITS.csvRows rows is refused, never cut short (23.12: the user is asked to narrow the view instead).
export function toCsv(header, rows) {
  if (rows.length > LIMITS.csvRows) {
    const e = new Error("TOO_MANY_ROWS");
    e.code = "TOO_MANY_ROWS";
    throw e;
  }
  return [header, ...rows].map((r) => r.map(csvCell).join(",")).join("\r\n") + "\r\n";
}

export function tableCsv(result, dims, mode, measures) {
  const header = [...dims.map(dimLabel), ...measures.map(measureLabel)];
  const rows = (result?.rows || []).map((r) => [
    ...dims.map((d) => (cellKind(r, d, mode) === "blank" ? "(blank)" : cellText(r, d, mode))),
    ...measures.map((m) => (r[m] == null ? null : Number(r[m]))),
  ]);
  return toCsv(header, rows);
}

export function pivotCsv(pivot) {
  const header = [...pivot.rowDims.map(dimLabel), ...pivot.columns.map((c) => c.label)];
  const rows = pivot.rows.map((r) => [
    ...r.labels.map((l) => (l.kind === "total" ? `All ${dimLabel(l.dim).toLowerCase()}` : l.kind === "blank" ? "(blank)" : l.value)),
    ...pivot.columns.map((c) => (r.cells[c.key] == null ? null : Number(r.cells[c.key]))),
  ]);
  return toCsv(header, rows);
}

// ---------------------------------------------------------------- errors from api.olap
const ERRORS = {
  NOT_ACTIVE: "Your account is not active, so the warehouse refused the query.",
  BAD_MODE: "Unknown mode.",
  BAD_DIMENSIONS: `Use at most ${LIMITS.dimensions} dimensions.`,
  BAD_MEASURES: "Pick between 1 and 14 measures.",
  DUPLICATE_NAME: "A dimension or measure is listed twice.",
  UNKNOWN_DIMENSION: "The warehouse does not know one of the dimensions.",
  UNKNOWN_MEASURE: "The warehouse does not know one of the measures.",
  BAD_DATE_RANGE: "The date range is not valid (at most 5 years).",
  BAD_LIMIT: "The row limit is not valid.",
  BAD_FILTERS: "The filters are not valid.",
  UNKNOWN_FILTER_DIMENSION: "The warehouse does not know one of the filter dimensions.",
  BAD_FILTER_VALUES: `A filter needs between 1 and ${LIMITS.filterValues} values.`,
  BAD_LEVEL: "Unknown stock coverage level.",
};
// PGRST202: function not found (migration 28 not applied yet). PGRST106: the api schema is not exposed.
// what: "olap" (api.olap) or "stock" (api.stock_coverage, migration 30), for the "not installed yet" message.
export function explainError(error, what = "olap") {
  if (!error) return null;
  const msg = String(error.message || error);
  if (error.code === "PGRST202" || /could not find the function/i.test(msg)) {
    return what === "stock"
      ? { kind: "missing", text: "The stock coverage report is not installed in the warehouse yet (migration 30, applied after the reporting layer of decision D24)." }
      : { kind: "missing", text: "The OLAP function is not installed in the warehouse yet (reporting layer, decision D24)." };
  }
  if (error.code === "PGRST106") {
    return { kind: "missing", text: "The api schema is not exposed in Supabase yet (decision D18)." };
  }
  const code = Object.keys(ERRORS).find((k) => msg.includes(k));
  return { kind: "error", text: code ? ERRORS[code] : `The query failed (${msg}).` };
}
