// UI tests for the Dashboard and Data Integration screens (Milestone 7). LOCAL ONLY.
//
//   node tests/ui/run_ui_tests.mjs <pg_socket_dir> <pg_port>      -> last line UI_RESULT <passed>/<failed>
//
// What is real: the Next.js app (production build), supabase-js in a real Chromium, the central database with every
// migration and its RLS/RPC permission checks, the two store databases from the approved baseline + 030 gateway, and
// the M6 runner code. What is imitated: Supabase Auth and PostgREST (tests/ui/stand_in.mjs) and the stores' HTTP layer.
// Expected numbers are computed independently with SQL as postgres and compared with what the screen shows.
// Screenshots (deviceScaleFactor 2) go to docs/evidence/screenshots/m7/.
import { spawn, execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";
import { makeWorld, USERS, STORES, CENTRAL_DB } from "./setup.mjs";
import { startStandIn, totp } from "./stand_in.mjs";

const { chromium } = createRequire(import.meta.url)("playwright");
const [SOCK = "/tmp/pgsock", PORT = "5432"] = process.argv.slice(2);
const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const SHOTS = join(ROOT, "docs/evidence/screenshots/m7");
const APP_PORT = 3107, KEY = "sb_publishable_UIlocalSTANDINkey0000";
mkdirSync(SHOTS, { recursive: true });

const results = [];
const check = (name, ok, detail = "") => { results.push(!!ok); console.log((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : `   [${String(detail).slice(0, 400)}]`)); };
const peso = (t) => Number(String(t).replace(/[^0-9.-]/g, ""));
const near = (a, b, tol = 1) => Math.abs(Number(a) - Number(b)) <= tol;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function manilaToday() { return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Manila" }).format(new Date()); }
function addDays(d, n) { const x = new Date(`${d}T00:00:00Z`); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); }

async function main() {
  // ---------------------------------------------------------------- world + stand-in
  const world = makeWorld(SOCK, PORT, (m) => console.log("setup: " + m));
  const w = await world.build();
  check("setup: runner loaded both stores (run 1 ok for PSG and KPOP)", w.runs[0].organizations.every((o) => o.ok) && w.runs[0].organizations.length === 2);
  check("setup: KpopHAVEN failure recorded as SOURCE_UNREACHABLE", w.runs[1].organizations[0]?.error_code === "SOURCE_UNREACHABLE");
  const sql = w.central;
  const si = await startStandIn(world.connect(CENTRAL_DB), { publishableKey: KEY, passwords: Object.fromEntries(Object.values(USERS).map((u) => [u.email, u.password])) });
  const API = `http://127.0.0.1:${si.port}`;

  // ---------------------------------------------------------------- database-level permission checks through HTTP
  const signIn = async (u) => (await (await fetch(`${API}/auth/v1/token?grant_type=password`, { method: "POST", headers: { apikey: KEY, "content-type": "application/json" }, body: JSON.stringify({ email: u.email, password: u.password }) })).json()).access_token;
  const rpc = (tok, fn, args = {}) => fetch(`${API}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: KEY, authorization: `Bearer ${tok}`, "content-profile": "api", "content-type": "application/json" }, body: JSON.stringify(args) });
  const get = (tok, path) => fetch(`${API}/rest/v1/${path}`, { headers: { apikey: KEY, authorization: `Bearer ${tok}`, "accept-profile": "api" } });
  const execTok = await signIn(USERS.exec), pendTok = await signIn(USERS.pending), adminTok = await signIn(USERS.admin);
  let r = await rpc(execTok, "admin_connection_overview");
  check("DB: Executive calling admin_connection_overview is refused (403 FORBIDDEN)", r.status === 403 && /FORBIDDEN/.test(await r.text()));
  r = await rpc(execTok, "admin_request_sync", { p_org_code: "PSG" });
  check("DB: Executive calling admin_request_sync is refused (403)", r.status === 403);
  r = await get(execTok, "v_sync_log?select=log_id&limit=5");
  const execLog = r.status === 200 ? await r.json() : null;
  check("DB: Executive sees no sync log rows (RLS)", r.status === 403 || (Array.isArray(execLog) && execLog.length === 0), `${r.status} ${JSON.stringify(execLog)?.slice(0, 80)}`);
  r = await get(pendTok, "v_daily_kpis?select=org_code&limit=5");
  const pendRows = r.status === 200 ? await r.json() : null;
  check("DB: pending (inactive) account reads no KPI rows", r.status === 403 || (Array.isArray(pendRows) && pendRows.length === 0), `${r.status}`);
  r = await rpc(adminTok, "admin_request_sync", { p_org_code: "PSG" });
  check("DB: Super Admin WITHOUT MFA (aal1) is refused for Sync Now (403 MFA_REQUIRED)", r.status === 403 && /MFA_REQUIRED/.test(await r.text()));
  r = await rpc(adminTok, "admin_connection_overview");
  const ov = r.status === 200 ? await r.json() : [];
  const ovText = JSON.stringify(ov);
  check("DB: Super Admin reads the overview without MFA (read only)", r.status === 200 && ov.length === 3, r.status);
  check("DB: overview never contains a store password or a full publishable key",
    !Object.values(STORES).some((s) => ovText.includes(s.password) || ovText.includes(s.key)), ovText.slice(0, 200));

  // ---------------------------------------------------------------- the app (production build)
  console.log("building the app against the stand-in …");
  const env = { ...process.env, NEXT_PUBLIC_SUPABASE_URL: API, NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY: KEY, NEXT_TELEMETRY_DISABLED: "1" };
  execFileSync("npx", ["next", "build"], { cwd: ROOT, env, stdio: ["ignore", "ignore", "inherit"] });
  const app = spawn("npx", ["next", "start", "-p", String(APP_PORT)], { cwd: ROOT, env, stdio: "ignore", detached: true });
  const BASE = `http://localhost:${APP_PORT}`;
  for (let i = 0; i < 60; i++) { try { if ((await fetch(BASE + "/login")).ok) break; } catch {} await sleep(500); }

  const browser = await chromium.launch();
  const newPage = async (vp = { width: 1440, height: 1000 }) => {
    const ctx = await browser.newContext({ viewport: vp, deviceScaleFactor: 2, timezoneId: "Asia/Manila", locale: "en-PH" });
    const page = await ctx.newPage();
    page.on("pageerror", (e) => console.log("  [browser error] " + e.message));
    return page;
  };
  const login = async (page, u) => {
    await page.goto(BASE + "/login");
    await page.fill('input[type="email"]', u.email);
    await page.fill('input[type="password"]', u.password);
    await page.click('button[type="submit"]');
    await page.waitForURL("**/dashboard", { timeout: 15000 });
  };
  const shot = (page, name, full = true) => page.screenshot({ path: join(SHOTS, `${name}.png`), fullPage: full });
  const navLabels = (page) => page.$$eval(".side-nav a span", (els) => els.map((e) => e.textContent.trim()));

  try {
    // ---------- signed out
    let page = await newPage();
    await page.goto(BASE + "/dashboard");
    await page.waitForURL("**/login", { timeout: 15000 });
    check("signed out: /dashboard redirects to /login", page.url().endsWith("/login"));
    await shot(page, "01_login", false);
    await page.context().close();

    // ---------- pending account
    page = await newPage();
    await login(page, USERS.pending);
    await page.waitForSelector("text=Your account is awaiting approval");
    check("pending account: sees 'awaiting approval' and no KPI tiles", (await page.$('[data-testid="kpi-net-sales"]')) === null);
    check("pending account: sidebar shows no pages", (await navLabels(page)).length === 0, (await navLabels(page)).join(","));
    await shot(page, "02_pending_account", false);
    await page.context().close();

    // ---------- Executive
    page = await newPage();
    await login(page, USERS.exec);
    const execNav = await navLabels(page);
    check("Executive: sidebar has Dashboard/Organizations/BI Analytics/Report Center only",
      JSON.stringify(execNav) === JSON.stringify(["Dashboard", "Organizations", "BI Analytics", "Report Center"]), execNav.join(","));
    await page.waitForSelector('[data-testid="period"]');
    await page.selectOption('[data-testid="period"]', "730d");
    await page.waitForSelector('[data-testid="kpi-net-sales"]', { timeout: 15000 });
    await sleep(500);

    const today = manilaToday(), from = addDays(today, -729);
    const exp = (await sql`
      select sum(net_sales_php) as net, sum(orders) as orders, sum(net_sales_costed_php) as costed, sum(gross_profit_php) as gp,
             sum(case when org_code = 'PSG' then net_sales_php else 0 end) as psg_net
      from api.v_daily_kpis where full_date between ${from} and ${today}`)[0];
    const tile = async (id) => (await page.textContent(`[data-testid="${id}"] .kpi-value`)).trim();
    const tileNote = async (id) => ((await page.textContent(`[data-testid="${id}"] .kpi-note`)) || "").trim();
    check(`dashboard (company, 24 months): net sales tile = SQL sum (${Number(exp.net).toFixed(2)})`, near(peso(await tile("kpi-net-sales")), exp.net), await tile("kpi-net-sales"));
    check("dashboard: orders tile = SQL sum", peso(await tile("kpi-orders")) === Number(exp.orders), await tile("kpi-orders"));
    const covExp = (Number(exp.costed) / Number(exp.net)) * 100;
    check(`dashboard: cost coverage tile = costed ÷ net (${covExp.toFixed(1)}%)`, (await tile("kpi-coverage")) === `${covExp.toFixed(1)}%`, await tile("kpi-coverage"));
    const marginExp = (Number(exp.gp) / Number(exp.costed)) * 100;
    check(`A1: margin = gross profit ÷ COSTED net sales (${marginExp.toFixed(1)}%), not ÷ all net sales`, (await tile("kpi-margin")) === `${marginExp.toFixed(1)}%`, await tile("kpi-margin"));
    check("A1: gross profit tile = SQL gross profit of costed lines", near(peso(await tile("kpi-gross-profit")), exp.gp), await tile("kpi-gross-profit"));
    check("A1: partial cost coverage is flagged (notice + 'Covers x% of net sales')",
      (await page.$('[data-testid="a1-note"]')) !== null && /Covers .*% of net sales/.test(await tileNote("kpi-gross-profit")));
    const ch = {};
    for (const c of ["Walk-in", "Online", "Unmapped"]) ch[c] = (await page.textContent(`[data-testid="channel-${c}"]`)) || "";
    check("channels: Walk-in, Online and Unmapped are three separate cards", Object.values(ch).every((t) => t.length > 0));
    check("channels: all sales are Unmapped (neither store sends a channel; A3) — Walk-in and Online show 0",
      /100\.0%/.test(ch.Unmapped) && /0 orders/.test(ch["Walk-in"]) && /0 orders/.test(ch.Online), JSON.stringify(ch).slice(0, 300));
    const psgRow = (await page.textContent('[data-testid="org-row-PSG"]')) || "";
    check("organizations table: PSG row shows its own net sales", psgRow.includes(new Intl.NumberFormat("en-PH", { style: "currency", currency: "PHP", maximumFractionDigits: 0 }).format(Number(exp.psg_net))), psgRow);
    check("organizations table: ZPU listed as pending with no figures", /ZPU Computers PH/.test(await page.textContent('[data-testid="org-table"]')));
    check("targets: empty state explains no store sends targets", /supports\.targets = false/.test(await page.textContent("body")));
    await shot(page, "03_dashboard_company_executive");

    // KpopHAVEN only: no cost recorded at all -> Not tracked, never 0
    await page.selectOption('[data-testid="org"]', "KPOP");
    await page.waitForFunction(() => document.querySelector('[data-testid="kpi-gross-profit"] .kpi-value')?.textContent.includes("Not tracked"), null, { timeout: 15000 });
    const k = (await sql`select sum(net_sales_php) as net, sum(costed_lines) as costed from api.v_daily_kpis where org_code = 'KPOP' and full_date between ${from} and ${today}`)[0];
    check("A1: KpopHAVEN (no cost data) shows gross profit 'Not tracked', not ₱0", (await tile("kpi-gross-profit")) === "Not tracked");
    check("A1: KpopHAVEN margin 'Not tracked' and coverage 0.0%", (await tile("kpi-margin")) === "Not tracked" && (await tile("kpi-coverage")) === "0.0%" && Number(k.costed) === 0);
    check("organization filter: KpopHAVEN net sales = SQL", near(peso(await tile("kpi-net-sales")), k.net), await tile("kpi-net-sales"));
    await shot(page, "04_dashboard_kpophaven_not_tracked");

    // Executive opening Data Integration directly
    await page.goto(BASE + "/data-integration");
    await page.waitForSelector("text=You don't have access to this page");
    check("Executive: /data-integration is refused by the app, and no connection cards render", (await page.$('[data-testid="conn-PSG"]')) === null);
    await shot(page, "05_executive_refused_data_integration", false);

    // phone width
    const phone = await newPage({ width: 390, height: 844 });
    await login(phone, USERS.exec);
    await phone.selectOption('[data-testid="period"]', "730d");
    await phone.waitForSelector('[data-testid="kpi-net-sales"]');
    await sleep(400);
    const overflow = await phone.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    check("phone width (390 px): no horizontal page scroll", overflow <= 1, `overflow ${overflow}px`);
    await shot(phone, "06_dashboard_phone");
    await phone.context().close();
    await page.context().close();

    // ---------- Super Admin: Data Integration
    page = await newPage();
    await login(page, USERS.admin);
    const adminNav = await navLabels(page);
    check("Super Admin: sidebar includes Data Integration", adminNav.includes("Data Integration"), adminNav.join(","));
    await page.goto(BASE + "/data-integration");
    await page.waitForSelector('[data-testid="conn-PSG"]', { timeout: 15000 });
    const card = async (c) => (await page.textContent(`[data-testid="conn-${c}"]`)) || "";
    check("PSG card: 'Up to date', last successful sync shown, next scheduled sync shown",
      /Up to date/.test(await card("PSG")) && !/Never/.test(await page.textContent('[data-testid="conn-PSG"] [data-testid="last-success"]'))
      && /in \d+ (minute|minutes|hour|hours|second|seconds)/.test(await page.textContent('[data-testid="conn-PSG"] [data-testid="next-sync"]')), await card("PSG"));
    check("KPOP card: 'Failing' with SOURCE_UNREACHABLE and a plain-language explanation",
      /Failing/.test(await card("KPOP")) && /SOURCE_UNREACHABLE/.test(await card("KPOP")) && (await page.$('[data-testid="conn-KPOP"] [data-testid="last-error"]')) !== null, await card("KPOP"));
    check("ZPU card: pending, not connected, no actions", /Not connected/.test(await card("ZPU_PENDING")) && (await page.$('[data-testid="conn-ZPU_PENDING"] [data-testid="sync-now"]')) === null);
    const runsText = await page.textContent('[data-testid="runs"]');
    check("sync runs table: shows the finished runs and the failed KPOP run with its code", /Finished/.test(runsText) && /Failed/.test(runsText) && /SOURCE_UNREACHABLE/.test(runsText));
    const batchRows = await page.$$eval('[data-testid="batches"] tbody tr', (x) => x.length);
    const bExp = (await sql`select count(*) filter (where records_received > 0 or status <> 'succeeded')::int as keep,
                                   count(*) filter (where not (records_received > 0 or status <> 'succeeded'))::int as empty from integration.sync_batch`)[0];
    check(`batches table: lists only batches that carried rows or failed (${batchRows} shown; DB: ${bExp.keep}, plus ${bExp.empty} empty windows counted, not listed)`,
      batchRows === Math.min(bExp.keep, 25) && new RegExp(`${bExp.empty} empty backfill windows`).test(await page.textContent('[data-testid="batches-note"]')), `${batchRows}`);
    const qText = (await page.textContent('[data-testid="quarantine"]').catch(() => "")) || "";
    const qOpen = Number((await sql`select count(*)::int as n from integration.quarantine_record where status = 'open'`)[0].n);
    check(`quarantine summary: ${qOpen} open rejected rows grouped by reason`, qOpen === 0 ? qText === "" : /PSG/.test(qText), qText.slice(0, 120));
    const html = await page.content();
    check("screen never contains a store password or a full publishable key",
      !Object.values(STORES).some((s) => html.includes(s.password) || html.includes(s.key)));
    await shot(page, "07_data_integration_super_admin");

    // Sync Now -> MFA step-up (enroll, wrong code, right code) -> request recorded
    await page.click('[data-testid="conn-PSG"] [data-testid="sync-now"]');
    await page.waitForSelector('[data-testid="mfa-dialog"]', { timeout: 15000 });
    await page.waitForSelector('[data-testid="totp-secret"]', { timeout: 15000 });
    check("Sync Now without MFA: the database answers MFA_REQUIRED and the app opens the MFA step-up (enrolment with QR code)",
      (await page.$('[data-testid="mfa-dialog"] img.qr')) !== null);
    await page.waitForFunction(() => document.querySelector('[data-testid="mfa-dialog"] img.qr')?.complete, null, { timeout: 10000 });
    check("the QR code image actually renders (decoded, non-zero size)", (await page.$eval('[data-testid="mfa-dialog"] img.qr', (i) => i.naturalWidth)) > 0);
    const secret = (await page.textContent('[data-testid="totp-secret"]')).trim();
    check("before verification the request was NOT recorded", (await sql`select sync_requested_at from org.org_connection c join org.organization o using (org_key) where o.org_code = 'PSG'`)[0].sync_requested_at === null);
    await shot(page, "08_mfa_enrolment", false);
    await page.fill('[data-testid="mfa-code"]', totp(secret) === "000000" ? "111111" : "000000");
    await page.click('[data-testid="mfa-submit"]');
    await page.waitForSelector('[data-testid="mfa-dialog"] [role="alert"]');
    check("wrong 6-digit code is rejected", /not valid/.test(await page.textContent('[data-testid="mfa-dialog"] [role="alert"]')));
    await page.fill('[data-testid="mfa-code"]', totp(secret));
    await page.click('[data-testid="mfa-submit"]');
    await page.waitForSelector('[data-testid="flash"]', { timeout: 15000 });
    check("after a valid code the action is retried and succeeds", /Sync requested for ProSportsGear PH/.test(await page.textContent('[data-testid="flash"]')));
    const req = (await sql`select sync_requested_at from org.org_connection c join org.organization o using (org_key) where o.org_code = 'PSG'`)[0].sync_requested_at;
    check("database: PSG sync_requested_at is set (the runner picks it up on its next 5-minute tick)", req !== null);
    const audit = Number((await sql`select count(*)::int as n from audit.audit_log where action = 'connection.sync_requested' and actor_id = ${USERS.admin.id}`)[0].n);
    check("audit log records the Sync Now request with the Super Admin as actor", audit >= 1, audit);
    await page.waitForSelector('[data-testid="conn-PSG"] [data-testid="sync-requested"]');
    check("PSG card shows 'Sync now requested'", true);
    await shot(page, "09_sync_requested");

    // the next runner tick (what pg_cron + the Edge Function do every 5 minutes), then reload
    const tick = await w.runOnce();
    check("runner tick: picks up the requested PSG sync and succeeds", tick.organizations.some((o) => o.org_code === "PSG" && o.ok), JSON.stringify(tick.organizations));
    await page.reload();
    await page.waitForSelector('[data-testid="conn-PSG"]');
    check("after the tick the request flag is cleared", (await page.$('[data-testid="conn-PSG"] [data-testid="sync-requested"]')) === null);

    // Configure (already aal2 now): secret key refused client-side; real values accepted; password never shown again
    await page.click('[data-testid="conn-KPOP"] [data-testid="configure"]');
    await page.waitForSelector('[data-testid="configure-dialog"]');
    check("configure form: password field starts empty (stored password is never sent back)", (await page.inputValue('[data-testid="cfg-password"]')) === "");
    check("configure form: publishable key starts empty, masked key only as a hint", (await page.inputValue('[data-testid="cfg-publishableKey"]')) === "");
    await page.fill('[data-testid="cfg-publishableKey"]', "sb_secret_abcdefghijklmnop123456");
    await page.fill('[data-testid="cfg-password"]', "short");
    await page.click('[data-testid="cfg-save"]');
    const formText = await page.textContent('[data-testid="configure-dialog"]');
    check("configure form: a secret key is refused before anything is sent", /That is a secret key/.test(formText));
    check("configure form: a short password is refused", /At least 16 characters/.test(formText));
    await shot(page, "10_configure_validation", false);
    // server-side refusal as well (the database is the authority, not the form)
    const legacySecret = "eyJhbGciOiJIUzI1NiJ9." + Buffer.from(JSON.stringify({ role: "service_role" })).toString("base64url") + ".sig";
    await page.fill('[data-testid="cfg-publishableKey"]', legacySecret);
    await page.fill('[data-testid="cfg-password"]', STORES.KPOP.password);
    await page.click('[data-testid="cfg-save"]');
    await page.waitForSelector('[data-testid="cfg-server-error"]', { timeout: 15000 });
    check("database refuses a service_role JWT pasted as the key (SECRET_KEY_REFUSED shown)", /anon \(publishable\) key/.test(await page.textContent('[data-testid="cfg-server-error"]')));
    await page.fill('[data-testid="cfg-publishableKey"]', STORES.KPOP.key);
    await page.click('[data-testid="cfg-save"]');
    await page.waitForSelector('[data-testid="configure-dialog"]', { state: "detached", timeout: 15000 });
    check("configure with the store's real values succeeds", /configured/.test(await page.textContent('[data-testid="flash"]')));

    // Disable / enable
    await page.click('[data-testid="conn-KPOP"] [data-testid="disable"]');
    await page.waitForFunction(() => /Paused/.test(document.querySelector('[data-testid="conn-KPOP"]')?.textContent || ""), null, { timeout: 15000 });
    check("disable KPOP: status Paused, next sync 'Disabled', Sync Now disabled",
      /Disabled/.test(await page.textContent('[data-testid="conn-KPOP"] [data-testid="next-sync"]')) && await page.isDisabled('[data-testid="conn-KPOP"] [data-testid="sync-now"]'));
    await page.click('[data-testid="conn-KPOP"] [data-testid="enable"]');
    await page.waitForSelector('[data-testid="conn-KPOP"] [data-testid="disable"]', { timeout: 15000 });
    check("enable KPOP again", true);
    // recover KPOP with a requested sync and a tick
    await page.click('[data-testid="conn-KPOP"] [data-testid="sync-now"]');
    await page.waitForFunction(() => /Sync requested for KpopHAVEN/.test(document.querySelector('[data-testid="flash"]')?.textContent || ""), null, { timeout: 15000 });
    const tick2 = await w.runOnce();
    await page.reload(); await page.waitForSelector('[data-testid="conn-KPOP"]');
    check("KPOP recovers after the store is reachable again: status 'Up to date'", tick2.organizations.some((o) => o.org_code === "KPOP" && o.ok) && /Up to date/.test(await card("KPOP")), await card("KPOP"));
    await shot(page, "11_data_integration_after_recovery");

    // D18 imitation: api schema not exposed
    si.state.exposeApi = false;
    await page.goto(BASE + "/dashboard");
    await page.waitForSelector("text=Access level unavailable", { timeout: 15000 });
    check("api schema not exposed (D18 pending): the app fails closed, names D18, and shows no figures",
      /decision D18/.test(await page.textContent("body")) && (await page.$('[data-testid="kpi-net-sales"]')) === null && (await navLabels(page)).length === 0);
    await shot(page, "12_dashboard_d18_not_exposed", false);
    si.state.exposeApi = true;
    await page.context().close();
  } finally {
    await browser.close();
    try { process.kill(-app.pid); } catch {}
    await si.close(); await world.close(); await sql.end();
  }
  const passed = results.filter(Boolean).length;
  console.log(`UI_RESULT ${passed}/${results.length - passed}`);
  process.exit(results.length - passed === 0 ? 0 : 1);
}
main().catch((e) => { console.error(e); console.log(`UI_RESULT ${results.filter(Boolean).length}/${results.filter((x) => !x).length + 1}`); process.exit(1); });
