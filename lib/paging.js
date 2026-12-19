// Reads more rows than one request may return.
//
// The Data API returns at most 1,000 rows per request (Supabase's max_rows), and it does so silently: asking for
// 2,000 rows returns the first 1,000 with no error. readAllPages asks for one page at a time, with a stable order,
// until it has `limit` rows or a page comes back short.
//
// fetchPage(from, to) must return the rows at positions from..to (inclusive, 0-based) of one fixed ordering.

export const PAGE_SIZE = 1000;

export async function readAllPages(fetchPage, limit, pageSize = PAGE_SIZE) {
  if (!Number.isInteger(pageSize) || pageSize < 1) throw new Error("pageSize must be a positive whole number");
  // An empty limit (0, null) means every row, as apiSelect has always treated it.
  const want = limit ? limit : Infinity;
  if (!(want > 0)) return [];
  const rows = [];
  for (let from = 0; rows.length < want; from += pageSize) {
    const size = Math.min(pageSize, want - rows.length);
    const page = (await fetchPage(from, from + size - 1)) || [];
    rows.push(...page);
    if (page.length < size) break;
  }
  return rows.length > want ? rows.slice(0, want) : rows;
}

// Order keys for apiSelect: a single column name, or a list of names (the later ones break ties, which keeps
// pages from overlapping or skipping rows when the first column has repeated values).
export function orderKeys(order) {
  if (!order) return [];
  return (Array.isArray(order) ? order : [order]).filter(Boolean);
}
