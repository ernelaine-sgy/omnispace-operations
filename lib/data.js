const PAGE = 1000;

// Each organization's data is exposed through the api_<org> schema (contract v1).
// RLS only lets a signed-in user read the organization named in their app_metadata.
export const orgDb = (supabase, org) => supabase.schema(`api_${org}`);

// PostgREST returns at most 1000 rows per request, so page through results.
// Usage: fetchAll(() => orgDb(supabase, org).from("expenses").select("*").order("source_expense_id"))
// Always add a stable .order() so pages do not overlap.
export async function fetchAll(makeQuery) {
  const rows = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await makeQuery().range(from, from + PAGE - 1);
    if (error) throw new Error(error.message);
    rows.push(...data);
    if (data.length < PAGE) break;
  }
  return rows;
}

// Everything the dashboard needs for one organization.
export async function loadDashboardData(supabase, org) {
  const db = orgDb(supabase, org);

  const [totals, targets, expenses, returns, products, latest] = await Promise.all([
    fetchAll(() => db.from("control_totals").select("control_date,order_lines,net_sales").order("control_date")),
    fetchAll(() =>
      db.from("targets").select("source_target_id,target_month,metric,target_amount").order("source_target_id")
    ),
    fetchAll(() => db.from("expenses").select("source_expense_id,expense_date,amount").order("source_expense_id")),
    fetchAll(() =>
      db.from("returns").select("source_return_id,returned_at,reason,refund_amount").order("source_return_id")
    ),
    fetchAll(() => db.from("products").select("source_product_id,sku,product_name").order("source_product_id")),
    db.from("inventory_snapshots").select("snapshot_date").order("snapshot_date", { ascending: false }).limit(1),
  ]);

  if (latest.error) throw new Error(latest.error.message);
  const snapDate = latest.data?.[0]?.snapshot_date || null;
  const snapshot = { date: snapDate, rows: [] };
  if (snapDate) {
    snapshot.rows = await fetchAll(() =>
      db
        .from("inventory_snapshots")
        .select("source_product_id,quantity_on_hand,quantity_reserved,reorder_level")
        .eq("snapshot_date", snapDate)
        .order("source_product_id")
    );
  }

  return { totals, targets, expenses, returns, products, snapshot };
}
