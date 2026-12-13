// Local tests of the sync runner (Milestone 6). LOCAL PostgreSQL only; no real Supabase project is contacted.
//
// Real parts: the two stores' databases built from the approved baseline, the 030 gateway, the central database with
// every migration, and the runner code (runner.ts, source.ts, db.ts) exactly as the Edge Function uses it.
// Imitated part: the HTTP layer of each store's Supabase project. A small server answers like Supabase Auth
// (/auth/v1/token, /auth/v1/logout) and like PostgREST for /rest/v1/rpc/{meta,get_page}: it switches to the
// authenticated (or anon) role with request.jwt.claims set, calls the REAL omnispace_sync functions, and maps
// SQLSTATEs to HTTP codes the way PostgREST does (42501 -> 401 anon / 403 signed in, PTxxx -> xxx, unexposed schema
// -> 406 PGRST106). Not tested here: index.ts (Deno.serve wrapper) and the pg_cron schedule.
//
// Usage: node run_tests.mjs <socket_dir> <port>      -> last line RUNNER_RESULT <passed>/<failed>
import http from "node:http";
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { randomBytes, randomUUID } from "node:crypto";
import postgres from "postgres";
import { runOnce, DEFAULTS } from "../runner.ts";
import { workerDb } from "../db.ts";

const [SOCK, PORT] = process.argv.slice(2);
const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = join(HERE, "..", "..", "..", "..");
const results = [];
const check = (name, ok, detail = "") => { results.push([!!ok, name]); console.log((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : `   [${String(detail).slice(0, 300)}]`)); };
const psql = (db, sqlText) => execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-At", "-q", "-v", "ON_ERROR_STOP=1"],
  { input: sqlText, encoding: "utf8" }).trim();
const connect = (db) => postgres({ path: `${SOCK}/.s.PGSQL.${PORT}`, user: "postgres", database: db, max: 4, onnotice: () => {} });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ------------------------------------------------------------------ the stores
const STORES = {
  PSG:  { db: "progear", src: "ProGear/migrations", dir: "task2_progear_v1.3", ref: "psgfakeprojectref000", key: "sb_publishable_psgFAKEkey0123456789" },
  KPOP: { db: "kpop",    src: "KpopHAVEN",          dir: "task2_kpop_v1.3",    ref: "kpopfakeprojectref00", key: "sb_publishable_kpopFAKEkey012345678" },
};
for (const s of Object.values(STORES)) {
  s.endpoint = `https://${s.ref}.supabase.co`;
  s.email = `omnispace-sync@${s.db}.test`;
  s.password = randomBytes(18).toString("base64url");
  s.userId = randomUUID();
}

function buildStores() {
  const work = mkdtempSync(join(tmpdir(), "m6-"));
  cpSync(join(ROOT, "baseline"), join(work, "baseline"), { recursive: true });
  const B = join(work, "baseline/approved_baseline"), S = join(work, "baseline/source_schema_references");
  for (const [code, s] of Object.entries(STORES)) {
    const out = execFileSync("bash", [join(B, s.dir, "run_all.sh"), join(S, s.src), join(B, "contract_v1.3"), SOCK, PORT], { encoding: "utf8" });
    check(`${code}: store database built from the approved baseline (${out.trim().split("\n").pop()})`, /checks passed/.test(out));
    execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", s.db, "-X", "-q", "-v", "ON_ERROR_STOP=1",
      "-f", join(ROOT, "source_side/030_omnispace_sync_access.sql")], { stdio: "ignore" });
    psql(s.db, `
      create or replace function auth.uid() returns uuid language sql stable as $f$
        select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                        (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid $f$;
      insert into auth.users (id, email) values ('${s.userId}', '${s.email}');
      insert into omnispace_sync.allowed_user (user_id) values ('${s.userId}');`);
  }
  rmSync(work, { recursive: true, force: true });
}

// ------------------------------------------------------------------ imitation of the stores' Supabase HTTP layer
const faults = { PSG: { down: false, fail503: 0, served503: 0 }, KPOP: { down: false, fail503: 0, served503: 0 } };
const servers = {};
function startFake(code) {
  const s = STORES[code], db = connect(s.db), tokens = new Map();
  const send = (res, status, body) => { res.writeHead(status, { "Content-Type": "application/json" }); res.end(body === undefined ? "" : JSON.stringify(body)); };
  const srv = http.createServer(async (req, res) => {
    let raw = ""; for await (const c of req) raw += c;
    const f = faults[code];
    if (f.fail503 > 0) { f.fail503--; f.served503++; return send(res, 503, { message: "Service Unavailable" }); }
    if (req.headers["apikey"] !== s.key) return send(res, 401, { message: "Invalid API key" });
    const url = new URL(req.url, "http://x");
    const auth = (req.headers["authorization"] ?? "").replace(/^Bearer /, "");
    if (url.pathname === "/auth/v1/token" && req.method === "POST") {
      const b = JSON.parse(raw || "{}");
      const row = await db`select id from auth.users where email = ${b.email ?? ""}`;
      if (b.email !== s.email || b.password !== s.password || row.length === 0) return send(res, 400, { error: "invalid_grant", error_description: "Invalid login credentials" });
      const t = "fake." + Buffer.from(JSON.stringify({ sub: row[0].id, role: "authenticated" })).toString("base64url") + "." + randomBytes(8).toString("hex");
      tokens.set(t, row[0].id);
      return send(res, 200, { access_token: t, token_type: "bearer", expires_in: 3600 });
    }
    if (url.pathname === "/auth/v1/logout") { if (tokens.delete(auth)) return send(res, 204); return send(res, 401, { message: "no session" }); }
    const m = url.pathname.match(/^\/rest\/v1\/rpc\/(meta|get_page)$/);
    if (!m) return send(res, 404, { code: "PGRST202", message: "not found" });
    if (req.headers["content-profile"] !== "omnispace_sync") return send(res, 406, { code: "PGRST106", message: "The schema must be one of the following: public, omnispace_sync" });
    let role = "anon", claims = { role: "anon" };
    if (auth) { if (!tokens.has(auth)) return send(res, 401, { code: "PGRST301", message: "JWSError" }); role = "authenticated"; claims = { sub: tokens.get(auth), role }; }
    const b = JSON.parse(raw || "{}");
    try {
      const out = await db.begin(async (tx) => {
        await tx.unsafe(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
        await tx.unsafe(`set local role ${role}`);
        return m[1] === "meta"
          ? await tx.unsafe(`select omnispace_sync.meta() as r`)
          : await tx.unsafe(`select omnispace_sync.get_page(entity => $1, updated_since => $2, after_key => $3, updated_until => $4, "limit" => $5) as r`,
                            [b.entity, b.updated_since, b.after_key ?? null, b.updated_until ?? null, b.limit ?? 500]);
      });
      return send(res, 200, out[0].r);
    } catch (e) {
      const st = e.code === "42501" ? (role === "anon" ? 401 : 403) : /^PT\d{3}$/.test(e.code ?? "") ? Number(e.code.slice(2)) : e.code === "P0001" ? 400 : 500;
      return send(res, st, { code: e.code, message: e.message });
    }
  });
  return new Promise((r) => srv.listen(0, "127.0.0.1", () => { servers[code] = { srv, db, port: srv.address().port }; r(); }));
}
// The runner's fetch: https://<ref>.supabase.co -> the local imitation; "down" means no answer at all.
const fetchImpl = async (url, init) => {
  const u = new URL(url);
  const code = Object.keys(STORES).find((c) => u.host === `${STORES[c].ref}.supabase.co`);
  if (!code) throw new TypeError("fetch failed (unknown host)");
  if (faults[code].down) throw new TypeError("fetch failed");
  return fetch(`http://127.0.0.1:${servers[code].port}${u.pathname}${u.search}`, init);
};

// ------------------------------------------------------------------ central database
function buildCentral(db) {
  psql("postgres", `drop database if exists ${db}; create database ${db};`);
  execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-f", join(ROOT, "supabase/tests/local_stubs.sql")], { stdio: "ignore" });
  const migs = execFileSync("bash", ["-c", `ls ${join(ROOT, "supabase/migrations")}/*.sql | sort`], { encoding: "utf8" }).trim().split("\n");
  for (const f of migs) execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-f", f], { stdio: "ignore" });
  psql(db, `insert into auth.users (id, email) values ('aaaaaaaa-0000-0000-0000-0000000000a1', 'admin@m6.test');
            update app.profiles set is_active = true, role = 'super_admin' where id = 'aaaaaaaa-0000-0000-0000-0000000000a1';`);
}
// a Super Admin call with MFA (aal2), as the browser would make it
const asAdmin = (db, stmt) => {
  try {
    return psql(db, `begin; select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000a1","role":"authenticated","aal":"aal2"}', true);
      set local role authenticated; ${stmt}; commit;`);
  } catch (e) { return "ERR " + String(e.stderr ?? e.message).split("\n")[0]; }
};
const configure = (db, code, s = STORES[code], pw = s.password) =>
  asAdmin(db, `select api.admin_configure_connection('${code}', '${s.endpoint}', '${s.key}', '${s.email}', '${pw}')`);

const OPTS = { ...DEFAULTS, fetchImpl, pageSize: 137, retryBaseMs: 5, requestTimeoutMs: 10_000, sleep: (ms) => sleep(ms), pageBudget: 100_000, deadlineMs: 600_000 };

async function main() {
  buildStores();
  await startFake("PSG"); await startFake("KPOP");
  buildCentral("omnispace_m6");
  const central = connect("omnispace_m6"); const W = workerDb(central);
  const q = async (text) => (await central.unsafe(text));
  const one = async (text) => Object.values((await central.unsafe(text))[0] ?? {})[0];

  // ---------- configuration (Super Admin RPCs) ----------
  const c1 = configure("omnispace_m6", "PSG"), c2 = configure("omnispace_m6", "KPOP");
  check("configure ProSportsGear connection (Super Admin, MFA)", !c1.startsWith("ERR"), c1);
  check("configure KpopHAVEN connection", !c2.startsWith("ERR"), c2);
  check("a secret key is refused when configuring", configure("omnispace_m6", "PSG", { ...STORES.PSG, key: "sb_secret_abcdefghijklmnop" }).includes("SECRET_KEY_REFUSED"));
  check("an endpoint that is not a Supabase project URL is refused", configure("omnispace_m6", "PSG", { ...STORES.PSG, endpoint: "https://evil.example.com" }).includes("BAD_ENDPOINT"));
  check("a short sync password is refused", configure("omnispace_m6", "PSG", STORES.PSG, "short").includes("WEAK_SYNC_PASSWORD"));
  check("configuring without MFA (aal1) is refused with MFA_REQUIRED", asAdmin("omnispace_m6",
    `select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000a1","role":"authenticated","aal":"aal1"}', true);
     select api.admin_configure_connection('PSG', '${STORES.PSG.endpoint}', '${STORES.PSG.key}', '${STORES.PSG.email}', '${STORES.PSG.password}')`).includes("MFA_REQUIRED"));
  const leak = await one(`select count(*) from (select row_to_json(c)::text t from org.org_connection c union all select details::text from audit.audit_log
                           union all select row_to_json(l)::text from integration.sync_log l) x where t like '%${STORES.PSG.password}%' or t like '%${STORES.KPOP.password}%'`);
  check("the sync passwords are in Vault only: not in connections, audit or logs", Number(leak) === 0, leak);
  check("both connections need enabling before anything runs", (await runOnce(W, OPTS)).organizations.length === 0);
  const en = asAdmin("omnispace_m6", `select api.admin_set_connection_enabled('PSG', true); select api.admin_set_connection_enabled('KPOP', true)`);
  check("enable both connections", !en.startsWith("ERR") && Number(await one(`select count(*) from org.org_connection where is_enabled`)) === 2, en);

  // ---------- first run: full backfill ----------
  console.log("   waiting 65 s for the adapters' 60-second settle window ...");
  await sleep(65_000);
  const r1 = await runOnce(W, OPTS);
  console.log("   run 1:", JSON.stringify(r1.organizations));
  check("run 1: both organizations synced", r1.organizations.length === 2 && r1.organizations.every((o) => o.ok && !o.more_pending), JSON.stringify(r1.organizations));
  const lines = async (code) => Number(await one(`select count(*) from core.fact_sales_line f join org.organization o using (org_key) where o.org_code = '${code}'`));
  check(`run 1: KpopHAVEN 933 sales lines loaded through the HTTP gateway (${await lines("KPOP")})`, (await lines("KPOP")) === 933);
  check(`run 1: ProSportsGear 729 sales lines loaded (${await lines("PSG")})`, (await lines("PSG")) === 729);
  check("run 1: KpopHAVEN reconciles on every day", Number(await one(`select count(*) filter (where status <> 'match') from integration.reconciliation r join org.organization o using (org_key) where o.org_code = 'KPOP'`)) === 0
        && Number(await one(`select count(*) from integration.reconciliation r join org.organization o using (org_key) where o.org_code = 'KPOP'`)) > 0);
  check("run 1: reporting refreshed (queue empty, summaries equal the Completed facts)",
    Number(await one(`select count(*) from integration.changed_date`)) === 0
    && (await one(`select (select sum(net_sales_php) from reporting.daily_org_channel) = (select sum(f.net_sales_php) from core.fact_sales_line f join core.dim_order_status s using (status_key) where s.status_name = 'Completed')`)) === true);
  check("run 1: a checkpoint per synced entity", Number(await one(`select count(*) from integration.sync_checkpoint`)) === 7,
        await one(`select string_agg(entity, ',') from integration.sync_checkpoint`));
  check("run 1: connections show ok with a last-success time", Number(await one(`select count(*) from org.org_connection where is_enabled and status = 'ok' and last_success_at is not null`)) === 2);
  check("run 1: the adapters' capabilities are recorded", Number(await one(`select count(distinct org_key) from org.org_capability`)) === 2);
  check("run 1: every batch closed (succeeded, or partial only where rows were quarantined)",
    Number(await one(`select count(*) from integration.sync_batch where status not in ('succeeded','partial') or (status = 'partial') <> (records_rejected > 0)`)) === 0);
  check("run 1: page cursors agree with the adapters' next.key (no CURSOR_KEY_MISMATCH)",
    Number(await one(`select count(*) from integration.sync_batch where failure_code is not null`)) === 0);

  // ---------- not due, then Sync now ----------
  check("run 2 right after: nothing is due (60-minute schedule)", (await runOnce(W, OPTS)).organizations.length === 0);
  asAdmin("omnispace_m6", `select api.admin_request_sync('KPOP')`);
  const r3 = await runOnce(W, OPTS);
  check("Sync now for KpopHAVEN: only KpopHAVEN runs, and with nothing changed nothing is loaded",
    r3.organizations.length === 1 && r3.organizations[0].org_code === "KPOP" && r3.organizations[0].loaded === 0, JSON.stringify(r3.organizations));
  check("Sync now is cleared after the run", (await one(`select sync_requested_at is null from org.org_connection c join org.organization o using (org_key) where o.org_code = 'KPOP'`)) === true);

  // ---------- incremental: the store changes ----------
  const kpopOrder = psql("kpop", `select id from public.orders where status = 'Shipped' order by id limit 1`);
  const before = await one(`select count(*) from core.fact_sales_line f join core.dim_order_status s using (status_key) join org.organization o using (org_key)
                             where o.org_code = 'KPOP' and s.status_name = 'Cancelled'`);
  const changedLines = psql("kpop", `update public.orders set status = 'Cancelled' where id = ${kpopOrder}; select count(*) from public.order_items where order_id = ${kpopOrder};`).split("\n").pop();
  console.log("   waiting 65 s after changing KpopHAVEN order", kpopOrder, "...");
  await sleep(65_000);
  asAdmin("omnispace_m6", `select api.admin_request_sync('KPOP')`);
  const r4 = await runOnce(W, OPTS);
  const k4 = r4.organizations[0];
  check(`incremental: only the changed rows are pulled (${k4?.received} records for ${changedLines} changed lines + their day's control total)`,
    k4?.ok && k4.received > 0 && k4.received <= Number(changedLines) + 2, JSON.stringify(k4));
  check("incremental: the cancelled order's lines are now Cancelled in the warehouse",
    Number(await one(`select count(*) from core.fact_sales_line f join core.dim_order_status s using (status_key) join org.organization o using (org_key)
                      where o.org_code = 'KPOP' and s.status_name = 'Cancelled'`)) === Number(before) + Number(changedLines));
  check("incremental: every KpopHAVEN day still reconciles, and the dashboard summaries match the facts",
    Number(await one(`select count(*) filter (where status <> 'match') from integration.reconciliation r join org.organization o using (org_key) where o.org_code = 'KPOP'`)) === 0
    && (await one(`select (select sum(net_sales_php) from reporting.daily_org_channel) = (select sum(f.net_sales_php) from core.fact_sales_line f join core.dim_order_status s using (status_key) where s.status_name = 'Completed')`)) === true);

  // ---------- failures ----------
  const lastErr = async (code) => await one(`select coalesce(last_error_code, '') || '|' || status from org.org_connection c join org.organization o using (org_key) where o.org_code = '${code}'`);
  const batchCount = async () => Number(await one(`select count(*) from integration.sync_batch`));
  const cpFingerprint = async () => await one(`select md5(string_agg(entity || cursor_updated_at::text || cursor_key, ',' order by entity, source_system_key)) from integration.sync_checkpoint`);
  let cp = await cpFingerprint();

  configure("omnispace_m6", "PSG", STORES.PSG, "a-wrong-password-but-long-enough");
  asAdmin("omnispace_m6", `select api.admin_request_sync('PSG')`);
  let b = await batchCount();
  let r = await runOnce(W, OPTS);
  check("wrong password: run fails with AUTH_FAILED, no batch opened, checkpoints unchanged",
    r.organizations[0]?.error_code === "AUTH_FAILED" && (await lastErr("PSG")) === "AUTH_FAILED|failed" && (await batchCount()) === b && (await cpFingerprint()) === cp, JSON.stringify(r.organizations));
  configure("omnispace_m6", "PSG");

  psql("progear", `delete from omnispace_sync.allowed_user`);
  r = await runOnce(W, OPTS);
  check("sync account removed from the gateway allow-list: GATEWAY_DENIED, nothing loaded",
    r.organizations[0]?.error_code === "GATEWAY_DENIED" && (await cpFingerprint()) === cp, JSON.stringify(r.organizations));
  psql("progear", `insert into omnispace_sync.allowed_user (user_id) values ('${STORES.PSG.userId}')`);

  faults.PSG.down = true;
  r = await runOnce(W, OPTS);
  check("store unreachable: SOURCE_UNREACHABLE after retries, connection marked failed",
    r.organizations[0]?.error_code === "SOURCE_UNREACHABLE" && (await lastErr("PSG")) === "SOURCE_UNREACHABLE|failed", JSON.stringify(r.organizations));
  faults.PSG.down = false;

  faults.PSG.fail503 = 2;
  r = await runOnce(W, OPTS);
  check("two transient 503s are retried and the run succeeds", r.organizations[0]?.ok === true && faults.PSG.served503 === 2 && (await lastErr("PSG")) === "|ok",
        JSON.stringify(r.organizations) + " 503s=" + faults.PSG.served503);

  configure("omnispace_m6", "KPOP", { ...STORES.PSG, key: STORES.PSG.key });   // KPOP's connection now points at ProSportsGear
  asAdmin("omnispace_m6", `select api.admin_request_sync('KPOP')`);
  b = await batchCount();
  r = await runOnce(W, OPTS);
  check("a connection pointing at the wrong store is refused (ORG_CODE_MISMATCH), nothing loaded",
    r.organizations[0]?.error_code === "ORG_CODE_MISMATCH" && (await batchCount()) === b, JSON.stringify(r.organizations));
  configure("omnispace_m6", "KPOP");

  const logLeak = await one(`select count(*) from integration.sync_log where message || details::text ~* '(fake\\.[A-Za-z0-9_-]+\\.|${STORES.PSG.password}|${STORES.KPOP.password}|sb_publishable_)'`);
  check("no password, token or key appears in the sync log", Number(logLeak) === 0, logLeak);
  check("failures are visible: sync_log has an error per failed run",
    Number(await one(`select count(*) from integration.sync_log where event = 'sync.run_failed'`)) >= 4);

  // ---------- resumability: a fresh central database, 3 pages per run ----------
  buildCentral("omnispace_m6b");
  configure("omnispace_m6b", "PSG"); configure("omnispace_m6b", "KPOP");
  asAdmin("omnispace_m6b", `select api.admin_set_connection_enabled('PSG', true); select api.admin_set_connection_enabled('KPOP', true)`);
  const central2 = connect("omnispace_m6b"); const W2 = workerDb(central2);
  let runs = 0, pending = true;
  while (pending && runs < 200) {
    const rr = await runOnce(W2, { ...OPTS, pageBudget: 10 });
    runs++;
    if (process.env.M6_DEBUG && (runs <= 6 || runs % 25 === 0)) {
      console.log(`   debug run ${runs}:`, JSON.stringify(rr.organizations.map((o) => [o.org_code, o.ok, o.error_code, o.more_pending, o.pages, o.received])),
        JSON.stringify(await central2.unsafe(`select s.system_code, w.entity, w.scanned_until from integration.sync_watermark w join org.source_system s using (source_system_key) order by 1, 2`)));
    }
    pending = rr.organizations.some((o) => o.more_pending) || (rr.organizations.length > 0 && rr.organizations.some((o) => !o.ok));
    if (rr.organizations.length === 0) pending = false;
  }
  let cfgErr = "";
  try { await runOnce(W2, { ...OPTS, pageBudget: 3 }); } catch (e) { cfgErr = e.code ?? ""; }
  check("a page budget too small to reach every entity is refused (CONFIG_ERROR)", cfgErr === "CONFIG_ERROR", cfgErr);
  const fp = `select md5(string_agg(row(o.org_code, f.source_order_line_id, s.status_name, f.quantity, f.net_sales_php, f.cogs_php)::text, ',' order by o.org_code, f.source_order_line_id))
              from core.fact_sales_line f join org.organization o using (org_key) join core.dim_order_status s using (status_key)`;
  const recFp = `select md5(string_agg(row(o.org_code, r.control_date, r.status, r.loaded_net_sales)::text, ',' order by o.org_code, r.control_date)) from integration.reconciliation r join org.organization o using (org_key)`;
  const sumFp = `select md5(string_agg(row(o.org_code, d.date_key, d.channel_key, d.orders, d.net_sales_php)::text, ',' order by o.org_code, d.date_key, d.channel_key)) from reporting.daily_org_channel d join org.organization o using (org_key)`;
  check(`resumable backfill: ${runs} small runs (10 pages each) end with exactly the same warehouse as one big run`,
    runs > 5 && (await central2.unsafe(fp))[0].md5 === (await central.unsafe(fp))[0].md5, `${runs} runs`);
  check("resumable backfill: same reconciliation and same dashboard summaries",
    (await central2.unsafe(recFp))[0].md5 === (await central.unsafe(recFp))[0].md5 && (await central2.unsafe(sumFp))[0].md5 === (await central.unsafe(sumFp))[0].md5);

  await central.end(); await central2.end();
  for (const c of Object.keys(servers)) { servers[c].srv.close(); await servers[c].db.end(); }
  psql("postgres", "drop database omnispace_m6; drop database omnispace_m6b;");
  const passed = results.filter(([ok]) => ok).length;
  console.log(`RUNNER_RESULT ${passed}/${results.length - passed}`);
  process.exit(passed === results.length ? 0 : 1);
}
main().catch((e) => { console.error("HARNESS ERROR", e); console.log(`RUNNER_RESULT 0/1`); process.exit(1); });
