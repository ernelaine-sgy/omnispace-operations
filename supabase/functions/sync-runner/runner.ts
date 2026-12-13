// OmniSpace sync runner core (Milestone 6, ADR 0008). Plain TypeScript, no runtime-specific APIs: the Edge Function
// entry (index.ts, Deno) and the local tests (Node 22) both call runOnce() with their own database and fetch.
//
// jsonb parameters are passed as plain objects: postgres.js serializes them itself (stringifying first would
// double-encode them into a JSON string).
//
// One run: for every organization that is due, sign in to its gateway, read meta(), then for each entity pull windows
// of at most 45 days ending one minute before now (System Documentation 22.5), page through them with the composite
// cursor, hand each page to integration.load_page, close the batch (which advances the checkpoint), then refresh the
// reporting summaries and record the connection's status. Every database call runs as omnispace_worker (see db.ts).
import { SourceClient, SyncError, type FetchLike } from "./source.ts";

export interface Db { call(sql: string, params?: unknown[]): Promise<any[]>; }

export interface RunOptions {
  fetchImpl: FetchLike;
  pageSize: number;            // 1..1000 (contract limit)
  windowDays: number;          // 45 (System Documentation)
  settleMs: number;            // 60_000: never ask for rows changed in the last minute
  maxRetries: number;          // transient HTTP failures
  retryBaseMs: number;
  requestTimeoutMs: number;
  pageBudget: number;          // max pages per run (all organizations); the rest continues next run
  deadlineMs: number;          // stop starting new pages after this many ms (Edge Function wall clock)
  sleep: (ms: number) => Promise<void>;
  now?: () => Date;
}

export const DEFAULTS: Omit<RunOptions, "fetchImpl" | "sleep"> = {
  pageSize: 500, windowDays: 45, settleMs: 60_000, maxRetries: 3, retryBaseMs: 500, requestTimeoutMs: 30_000,
  pageBudget: 400, deadlineMs: 120_000,
};

// The adapter's record key for each entity (the second half of the composite cursor). Checked against the adapter's
// own next.key on every non-final page; a mismatch stops the batch rather than risk skipping rows.
const KEY_FIELD: Record<string, (r: any) => string | undefined> = {
  order_lines: (r) => r.source_order_line_id,
  returns: (r) => r.source_return_line_id,
  products: (r) => r.source_product_id,
  control_totals: (r) => r.control_date,
  expenses: (r) => r.source_expense_id,
  targets: (r) => r.source_target_id,
  inventory_snapshots: (r) => (r.snapshot_date && r.source_product_id ? `${r.snapshot_date}|${r.source_product_id}` : undefined),
};

const iso = (d: Date) => d.toISOString();               // always yyyy-mm-ddThh:mm:ss.mmmZ, the contract's ts_utc

export interface OrgResult { org_code: string; ok: boolean; error_code?: string; more_pending: boolean;
  batches: number; pages: number; received: number; loaded: number; rejected: number; }
export interface RunSummary { started_at: string; organizations: OrgResult[]; pages: number; stale_marked: number; raw_purged: number; }

class Budget {
  pages = 0;
  private o: RunOptions; private start: number; private clock: () => number;
  constructor(o: RunOptions, start: number, clock: () => number) { this.o = o; this.start = start; this.clock = clock; }
  exhausted() { return this.pages >= this.o.pageBudget || this.clock() - this.start >= this.o.deadlineMs; }
}

async function log(db: Db, org: number, batch: string | null, level: string, event: string, message: string, details: object = {}) {
  await db.call(`insert into integration.sync_log (org_key, batch_id, level, event, message, details) values ($1, $2, $3, $4, $5, $6::jsonb)`,
    [org, batch, level, event, message.slice(0, 2000), details]);
}

/** Pull one entity for one organization, window after window, until caught up or out of budget. */
async function syncEntity(db: Db, src: SourceClient, org: { org_key: number; source_system_key: number }, entity: string,
                          o: RunOptions, budget: Budget, res: OrgResult): Promise<"done" | "budget"> {
  const start = (await db.call(`select integration.next_window($1::smallint, $2) as w`, [org.source_system_key, entity]))[0].w;
  let since: string = start.since;
  let after: string | null = start.after_key;
  const runType = start.first_run ? "backfill" : "incremental";
  const limitTs = new Date((o.now?.() ?? new Date()).getTime() - o.settleMs);
  while (true) {
    if (new Date(since).getTime() >= limitTs.getTime()) return "done";
    if (budget.exhausted()) return "budget";
    const until = new Date(Math.min(limitTs.getTime(), new Date(since).getTime() + o.windowDays * 86_400_000));
    const batch: string = (await db.call(
      `select integration.open_batch($1::smallint, $2::smallint, $3, $4, $5::timestamptz, $6, $7::timestamptz) as b`,
      [org.org_key, org.source_system_key, entity, runType, since, after, iso(until)]))[0].b;
    res.batches++;
    let pSince = since, pAfter = after, lastCursor: { t: string; k: string } | null = null, stopped: "budget" | null = null;
    try {
      while (true) {
        const page = await src.getPage(entity, pSince, pAfter, iso(until), o.pageSize);
        budget.pages++; res.pages++;
        if (page?.entity !== entity || page?.contract_version !== "1.3" || !Array.isArray(page?.data) || page.count !== page.data.length) {
          throw new SyncError("BAD_RESPONSE", "the page does not have the contract v1.3 envelope");
        }
        const sum = (await db.call(`select integration.load_page($1::uuid, $2::jsonb) as s`, [batch, page]))[0].s;
        res.received += sum.received; res.loaded += sum.loaded; res.rejected += sum.rejected;
        const last = page.data[page.data.length - 1];
        if (page.next) {
          const derived = last ? KEY_FIELD[entity]?.(last) : undefined;
          if (last && derived !== page.next.key) throw new SyncError("CURSOR_KEY_MISMATCH", `derived key does not match the adapter's next.key for ${entity}`);
          lastCursor = { t: page.next.updated_at, k: page.next.key };
          await db.call(`select integration.record_cursor($1::uuid, $2::timestamptz, $3)`, [batch, lastCursor.t, lastCursor.k]);
          pSince = lastCursor.t; pAfter = lastCursor.k;
          if (budget.exhausted()) { stopped = "budget"; break; }
          continue;
        }
        if (last) {
          const k = KEY_FIELD[entity]?.(last);
          if (!k || typeof last.source_updated_at !== "string") throw new SyncError("BAD_RESPONSE", "last record has no cursor fields");
          lastCursor = { t: last.source_updated_at, k };
          await db.call(`select integration.record_cursor($1::uuid, $2::timestamptz, $3)`, [batch, lastCursor.t, lastCursor.k]);
        }
        break;
      }
    } catch (e) {
      const code = e instanceof SyncError ? e.code : "LOAD_ERROR";
      await db.call(`select integration.finish_batch($1::uuid, $2)`, [batch, code]);
      await log(db, org.org_key, batch, "error", "sync.batch_failed", e instanceof Error ? e.message : String(e), { entity, code });
      throw e instanceof SyncError ? e : new SyncError("LOAD_ERROR", "loading a page failed");
    }
    const fin = (await db.call(`select integration.finish_batch($1::uuid, null, $2) as f`, [batch, stopped === null]))[0].f;
    await log(db, org.org_key, batch, fin.status === "partial" ? "warning" : "info", "sync.batch_finished",
      `${entity}: ${fin.status}`, { entity, status: fin.status, checkpoint: fin.checkpoint });
    if (stopped) return "budget";
    if (until.getTime() >= limitTs.getTime()) return "done";
    // next window starts where this completed window ended (the watermark just recorded)
    since = iso(until); after = null;
  }
}

async function syncOrg(db: Db, org: { org_key: number; org_code: string; source_system_key: number }, o: RunOptions, budget: Budget): Promise<OrgResult> {
  const res: OrgResult = { org_code: org.org_code, ok: false, more_pending: false, batches: 0, pages: 0, received: 0, loaded: 0, rejected: 0 };
  let src: SourceClient | null = null;
  try {
    const c = (await db.call(`select integration.connection_credentials($1::smallint) as c`, [org.org_key]))[0].c;
    src = new SourceClient(c.endpoint, c.publishable_key, o);
    await src.signIn(c.sync_email, c.sync_password);
    const meta = await src.meta();
    let entities: string[];
    try {
      entities = (await db.call(`select integration.record_capability($1::smallint, $2::jsonb) as e`, [org.org_key, meta]))[0].e;
    } catch (e) {
      const m = e instanceof Error ? e.message : "";
      throw new SyncError(m.includes("ORG_CODE_MISMATCH") ? "ORG_CODE_MISMATCH" : m.includes("CONTRACT_VERSION") ? "CONTRACT_VERSION_UNSUPPORTED" : "BAD_META", m.slice(0, 200));
    }
    for (const entity of entities) {
      if ((await syncEntity(db, src, org, entity, o, budget, res)) === "budget") { res.more_pending = true; break; }
    }
    const r = (await db.call(`select reporting.refresh_changed() as r`))[0].r;
    res.ok = true;
    await db.call(`select integration.finish_run($1::smallint, true, null, $2)`, [org.org_key, res.more_pending]);
    await log(db, org.org_key, null, "info", "sync.run_finished", `${org.org_code}: ${res.more_pending ? "partial, continues next run" : "up to date"}`,
      { pages: res.pages, received: res.received, loaded: res.loaded, rejected: res.rejected, refreshed_dates: r.dates });
  } catch (e) {
    res.error_code = e instanceof SyncError ? e.code : "RUNNER_ERROR";
    // whatever did load before the failure is in the warehouse: keep the dashboards consistent with it
    try { await db.call(`select reporting.refresh_changed()`); } catch { /* the next successful run refreshes */ }
    await db.call(`select integration.finish_run($1::smallint, false, $2)`, [org.org_key, res.error_code]);
    await log(db, org.org_key, null, "error", "sync.run_failed", `${org.org_code}: ${res.error_code}`, { code: res.error_code });
  } finally {
    await src?.signOut();
  }
  return res;
}

export async function runOnce(db: Db, o: RunOptions): Promise<RunSummary> {
  // Each run asks every entity at least once for its newest minute of changes (one page each), so a budget smaller
  // than the number of entities could never reach the last ones and would report "more pending" forever.
  if (o.pageBudget < 10) throw new SyncError("CONFIG_ERROR", "pageBudget must be at least 10 (one page per entity, plus progress)");
  if (o.pageSize < 1 || o.pageSize > 1000) throw new SyncError("CONFIG_ERROR", "pageSize must be 1..1000 (contract limit)");
  const now = o.now?.() ?? new Date();
  const budget = new Budget(o, Date.now(), () => Date.now());
  const due = await db.call(`select org_key, org_code, source_system_key from integration.due_connections($1::timestamptz)`, [iso(now)]);
  const organizations: OrgResult[] = [];
  for (const org of due) {
    if (budget.exhausted()) break;
    organizations.push(await syncOrg(db, { org_key: Number(org.org_key), org_code: org.org_code, source_system_key: Number(org.source_system_key) }, o, budget));
  }
  const stale = (await db.call(`select integration.mark_stale($1::timestamptz) as n`, [iso(now)]))[0].n;
  const purged = (await db.call(`select integration.purge_raw_records() as n`))[0].n;
  return { started_at: iso(now), organizations, pages: budget.pages, stale_marked: Number(stale), raw_purged: Number(purged) };
}
