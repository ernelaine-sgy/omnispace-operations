// Builds the LOCAL world the UI tests run against. Nothing here contacts a real Supabase project.
//  - two store databases from a COPY of the approved baseline + the 030 gateway (as in the M6 runner tests),
//  - an imitation of each store's Supabase HTTP layer (Auth + the two omnispace_sync RPCs) for the runner,
//  - the central database with every migration (local_stubs.sql stands in for Supabase's auth and vault schemas),
//  - three users: a Super Admin, an Executive, and a pending (inactive) account,
//  - connections configured and enabled through the real admin RPCs (aal2 claims), then the REAL runner code
//    (runner.ts / db.ts) pulls both stores, and one KpopHAVEN run is made to fail (store unreachable) so the screen
//    has a real failure to show.
import http from "node:http";
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { randomBytes, randomUUID } from "node:crypto";
import postgres from "postgres";
import { runOnce, DEFAULTS } from "../../supabase/functions/sync-runner/runner.ts";
import { workerDb } from "../../supabase/functions/sync-runner/db.ts";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
export const CENTRAL_DB = "omnispace_ui";
export const USERS = {
  admin:   { id: "c0c0c0c0-0000-4000-8000-0000000000a1", email: "admin@omnispace.test",   role: "super_admin", active: true,  name: "Ana Admin" },
  exec:    { id: "c0c0c0c0-0000-4000-8000-0000000000e1", email: "exec@omnispace.test",    role: "executive",   active: true,  name: "Eli Executive" },
  pending: { id: "c0c0c0c0-0000-4000-8000-0000000000b1", email: "pending@omnispace.test", role: "executive",   active: false, name: "Pat Pending" },
};
// local-only throwaway passwords for the stand-in's fake Auth (never used anywhere real)
for (const u of Object.values(USERS)) u.password = "ui-" + randomBytes(9).toString("base64url");

export const STORES = {
  PSG:  { db: "ui_progear", src: "ProGear/migrations", dir: "task2_progear_v1.3", ref: "psgfakeprojectref000", key: "sb_publishable_psgFAKEkey0123456789" },
  KPOP: { db: "ui_kpop",    src: "KpopHAVEN",          dir: "task2_kpop_v1.3",    ref: "kpopfakeprojectref00", key: "sb_publishable_kpopFAKEkey012345678" },
};
for (const s of Object.values(STORES)) {
  s.endpoint = `https://${s.ref}.supabase.co`; s.email = `omnispace-sync@${s.ref.slice(0, 4)}.test`;
  s.password = randomBytes(18).toString("base64url"); s.userId = randomUUID();
}

export function makeWorld(SOCK, PORT, log = console.log) {
  process.env.PGOPTIONS = "-c client_min_messages=warning";
  const psql = (db, text) => execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-At", "-q", "-v", "ON_ERROR_STOP=1"], { input: text, encoding: "utf8" }).trim();
  const psqlFile = (db, f) => execFileSync("psql", ["-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-f", f], { stdio: "ignore" });
  const connect = (db) => postgres({ path: `${SOCK}/.s.PGSQL.${PORT}`, user: "postgres", database: db, max: 6, onnotice: () => {} });

  function buildStores() {
    const work = mkdtempSync(join(tmpdir(), "ui-"));
    cpSync(join(ROOT, "baseline"), join(work, "baseline"), { recursive: true });   // never build from the protected original
    const B = join(work, "baseline/approved_baseline"), S = join(work, "baseline/source_schema_references");
    for (const [code, s] of Object.entries(STORES)) {
      // run_all.sh builds the database named by the task folder; rename it to our test name afterwards
      const out = execFileSync("bash", [join(B, s.dir, "run_all.sh"), join(S, s.src), join(B, "contract_v1.3"), SOCK, PORT], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
      if (!/checks passed/.test(out)) throw new Error(`${code} store build failed:\n${out}`);
      const built = { PSG: "progear", KPOP: "kpop" }[code];
      psql("postgres", `drop database if exists ${s.db}; alter database ${built} rename to ${s.db};`);
      psqlFile(s.db, join(ROOT, "source_side/030_omnispace_sync_access.sql"));
      psql(s.db, `
        create or replace function auth.uid() returns uuid language sql stable as $f$
          select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                          (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid $f$;
        insert into auth.users (id, email) values ('${s.userId}', '${s.email}');
        insert into omnispace_sync.allowed_user (user_id) values ('${s.userId}');`);
      log(`store ${code}: built from a copy of the approved baseline + 030 gateway`);
    }
    rmSync(work, { recursive: true, force: true });
  }

  const faults = { PSG: { down: false }, KPOP: { down: false } };
  const fakes = {};
  function startStoreFake(code) {
    const s = STORES[code], db = connect(s.db), tokens = new Map();
    const send = (res, st, body) => { res.writeHead(st, { "Content-Type": "application/json" }); res.end(body === undefined ? "" : JSON.stringify(body)); };
    const srv = http.createServer(async (req, res) => {
      let raw = ""; for await (const c of req) raw += c;
      if (req.headers["apikey"] !== s.key) return send(res, 401, { message: "Invalid API key" });
      const url = new URL(req.url, "http://x"), auth = (req.headers["authorization"] ?? "").replace(/^Bearer /, "");
      if (url.pathname === "/auth/v1/token") {
        const b = JSON.parse(raw || "{}");
        if (b.email !== s.email || b.password !== s.password) return send(res, 400, { error: "invalid_grant", error_description: "Invalid login credentials" });
        const t = "fake." + Buffer.from(JSON.stringify({ sub: s.userId, role: "authenticated" })).toString("base64url") + "." + randomBytes(8).toString("hex");
        tokens.set(t, s.userId); return send(res, 200, { access_token: t, token_type: "bearer", expires_in: 3600 });
      }
      if (url.pathname === "/auth/v1/logout") { tokens.delete(auth); return send(res, 204); }
      const m = url.pathname.match(/^\/rest\/v1\/rpc\/(meta|get_page)$/);
      if (!m) return send(res, 404, { code: "PGRST202", message: "not found" });
      if (req.headers["content-profile"] !== "omnispace_sync") return send(res, 406, { code: "PGRST106", message: "schema not exposed" });
      if (!tokens.has(auth)) return send(res, 401, { code: "PGRST301", message: "JWSError" });
      const b = JSON.parse(raw || "{}");
      try {
        const out = await db.begin(async (tx) => {
          await tx.unsafe(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: tokens.get(auth), role: "authenticated" })]);
          await tx.unsafe(`set local role authenticated`);
          return m[1] === "meta" ? tx.unsafe(`select omnispace_sync.meta() as r`)
            : tx.unsafe(`select omnispace_sync.get_page(entity => $1, updated_since => $2, after_key => $3, updated_until => $4, "limit" => $5) as r`,
                        [b.entity, b.updated_since, b.after_key ?? null, b.updated_until ?? null, b.limit ?? 500]);
        });
        return send(res, 200, out[0].r);
      } catch (e) {
        const st = e.code === "42501" ? 403 : /^PT\d{3}$/.test(e.code ?? "") ? Number(e.code.slice(2)) : 500;
        return send(res, st, { code: e.code, message: e.message });
      }
    });
    return new Promise((r) => srv.listen(0, "127.0.0.1", () => { fakes[code] = { srv, db, port: srv.address().port }; r(); }));
  }
  const fetchImpl = async (url, init) => {
    const u = new URL(url), code = Object.keys(STORES).find((c) => u.host === `${STORES[c].ref}.supabase.co`);
    if (!code) throw new TypeError("fetch failed (unknown host)");
    if (faults[code].down) throw new TypeError("fetch failed");
    return fetch(`http://127.0.0.1:${fakes[code].port}${u.pathname}${u.search}`, init);
  };

  function buildCentral() {
    psql("postgres", `drop database if exists ${CENTRAL_DB}; create database ${CENTRAL_DB};`);
    psqlFile(CENTRAL_DB, join(ROOT, "supabase/tests/local_stubs.sql"));
    const migs = execFileSync("bash", ["-c", `ls ${join(ROOT, "supabase/migrations")}/*.sql | sort`], { encoding: "utf8" }).trim().split("\n");
    for (const f of migs) psqlFile(CENTRAL_DB, f);
    for (const u of Object.values(USERS)) {
      psql(CENTRAL_DB, `insert into auth.users (id, email) values ('${u.id}', '${u.email}');
        update app.profiles set role = '${u.role}', is_active = ${u.active}, full_name = '${u.name}' where id = '${u.id}';`);
    }
    log(`central database: ${migs.length} migrations, 3 users (Super Admin, Executive, pending)`);
    return migs.length;
  }
  // an admin RPC with aal2 claims, as the browser makes it after MFA (setup only; the UI tests go through the screens)
  const asAdmin = (stmt) => psql(CENTRAL_DB, `begin; select set_config('request.jwt.claims', '{"sub":"${USERS.admin.id}","role":"authenticated","aal":"aal2"}', true);
      set local role authenticated; ${stmt}; commit;`);

  const OPTS = { ...DEFAULTS, fetchImpl, pageSize: 250, retryBaseMs: 5, requestTimeoutMs: 10_000, sleep: (ms) => new Promise((r) => setTimeout(r, ms)), pageBudget: 100_000, deadlineMs: 600_000 };

  return {
    psql, connect, faults, fetchImpl, OPTS, asAdmin,
    async build() {
      buildStores();
      await startStoreFake("PSG"); await startStoreFake("KPOP");
      const migrations = buildCentral();
      const central = connect(CENTRAL_DB), W = workerDb(central);
      for (const code of ["PSG", "KPOP"]) {
        const s = STORES[code];
        asAdmin(`select api.admin_configure_connection('${code}', '${s.endpoint}', '${s.key}', '${s.email}', '${s.password}')`);
        asAdmin(`select api.admin_set_connection_enabled('${code}', true)`);
      }
      // the runner's windows end one minute before now: the stores' rows were just written, so wait past that
      log("waiting 65 s so the stores' freshly built rows fall inside the runner's window …");
      await new Promise((r) => setTimeout(r, 65_000));
      const r1 = await runOnce(W, OPTS);
      log(`runner run 1: ${JSON.stringify(r1.organizations.map((o) => ({ org: o.org_code, ok: o.ok, loaded: o.loaded, rejected: o.rejected })))}`);
      // a real failure for the screen: KpopHAVEN unreachable on a requested run
      faults.KPOP.down = true;
      asAdmin(`select api.admin_request_sync('KPOP')`);
      const r2 = await runOnce(W, OPTS);
      faults.KPOP.down = false;
      log(`runner run 2 (KpopHAVEN made unreachable): ${JSON.stringify(r2.organizations.map((o) => ({ org: o.org_code, ok: o.ok, error: o.error_code })))}`);
      return { central, W, migrations, runs: [r1, r2], runOnce: () => runOnce(W, OPTS) };
    },
    async close() { for (const f of Object.values(fakes)) { f.srv.close(); await f.db.end(); } },
  };
}
