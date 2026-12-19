// Tests for lib/syncHook.js (store change pings -> early warehouse load) and lib/paging.js (reading past the Data
// API's 1,000-row page). No database, no network, no installed packages: node scripts/test_sync_hook.mjs
import { readAllPages, orderKeys } from "../lib/paging.js";
import {
  handleSyncHook,
  hookConfig,
  parseSignatureHeader,
  sign,
  verifySignature,
  hasWaitingRun,
  readOrg,
  DEFAULT_REPO,
} from "../lib/syncHook.js";

let pass = 0;
let fail = 0;
function check(ok, what) {
  if (ok) pass += 1;
  else fail += 1;
  console.log(`${ok ? "PASS" : "FAIL"}  ${what}`);
}

// ------------------------------------------------------------------ paging
function fakeTable(n) {
  const rows = Array.from({ length: n }, (_, i) => ({ i }));
  const requests = [];
  const fetchPage = async (from, to) => {
    requests.push([from, to]);
    return rows.slice(from, Math.min(to + 1, 1000 + from)); // the server never returns more than 1,000
  };
  return { rows, requests, fetchPage };
}

{
  const t = fakeTable(2500);
  const got = await readAllPages(t.fetchPage, 20000);
  check(got.length === 2500 && got[2499].i === 2499, "2,500 rows with limit 20,000: every row comes back");
  check(JSON.stringify(t.requests) === "[[0,999],[1000,1999],[2000,2999]]", "read in pages of 1,000 (0-999, 1000-1999, 2000-2999)");
}
{
  const t = fakeTable(2500);
  const got = await readAllPages(t.fetchPage, 500);
  check(got.length === 500 && t.requests.length === 1 && t.requests[0][1] === 499, "limit 500: one request for rows 0-499");
}
{
  const t = fakeTable(1500);
  const got = await readAllPages(t.fetchPage, 1200);
  check(got.length === 1200 && JSON.stringify(t.requests) === "[[0,999],[1000,1199]]", "limit 1,200: the second page asks only for the 200 still needed");
}
{
  const t = fakeTable(2000);
  const got = await readAllPages(t.fetchPage, 0);
  check(got.length === 2000 && t.requests.length === 3, "limit 0 means every row (as before); an empty last page ends the read");
}
{
  const t = fakeTable(0);
  const got = await readAllPages(t.fetchPage, 1000);
  check(got.length === 0 && t.requests.length === 1, "an empty view gives [] after one request");
}
{
  let threw = false;
  try {
    await readAllPages(async () => {
      throw new Error("permission denied");
    }, 10);
  } catch (e) {
    threw = e.message === "permission denied";
  }
  check(threw, "an error from the Data API is passed on, not swallowed");
}
check(JSON.stringify(orderKeys("a")) === '["a"]' && JSON.stringify(orderKeys(["a", "b"])) === '["a","b"]' && orderKeys(null).length === 0,
  "order keys: a name or a list of names");

// The ZPU stock list as it stood on 19 Dec 2026: 29 PSG + 28 KPOP + 548 ZPU rows, sorted by product name. ZPU's
// product names all start with "Z", so they sort last.
{
  const inv = [
    ...Array.from({ length: 29 }, (_, i) => ({ org_code: "PSG", product_name: `M product ${String(i).padStart(3, "0")}` })),
    ...Array.from({ length: 28 }, (_, i) => ({ org_code: "KPOP", product_name: `B album ${String(i).padStart(3, "0")}` })),
    ...Array.from({ length: 548 }, (_, i) => ({ org_code: "ZPU", product_name: `Z part ${String(i).padStart(3, "0")}` })),
  ].sort((a, b) => a.product_name.localeCompare(b.product_name));
  const server = async (from, to) => inv.slice(from, Math.min(to + 1, from + 1000));
  const before = await readAllPages(server, 500);
  const after = await readAllPages(server, 20000);
  const zpu = (rows) => rows.filter((r) => r.org_code === "ZPU").length;
  check(zpu(before) === 443, "old request (limit 500) showed only 443 of ZPU's 548 products (the bug)");
  check(zpu(after) === 548 && after.length === 605, "new request (limit 20,000) shows all 548 ZPU products and all 605 rows");
}

// ------------------------------------------------------------------ sync hook
const SECRET = "zpu-secret-for-tests-0123456789abcdef";
const NOW = 1797640000000; // a fixed clock (ms)
const BODY = JSON.stringify({ org: "ZPU", sent_at: "2026-12-19T00:52:24.250Z" });
const header = (t = Math.floor(NOW / 1000), body = BODY, secret = SECRET) => `t=${t},v1=${sign(secret, t, body)}`;
const ENV = {
  OMNISPACE_SYNC_HOOK_ENABLED: "true",
  OMNISPACE_SYNC_HOOK_SECRET_ZPU: SECRET,
  OMNISPACE_GITHUB_DISPATCH_TOKEN: "github-token-for-tests",
};

function fakeGitHub({ runs = [], dispatchStatus = 204, listStatus = 200 } = {}) {
  const calls = [];
  const fetchImpl = async (url, opts) => {
    calls.push({ url, opts });
    if (opts.method === "GET") return { ok: listStatus === 200, status: listStatus, json: async () => ({ workflow_runs: runs }) };
    return { ok: dispatchStatus < 300, status: dispatchStatus };
  };
  return { calls, fetchImpl };
}

async function hook({ env = ENV, body = BODY, sig = header(), gh = fakeGitHub(), now = NOW } = {}) {
  const res = await handleSyncHook({ body, signatureHeader: sig, env, fetchImpl: gh.fetchImpl, nowMs: now });
  return { res, gh };
}

{
  const { res, gh } = await hook({ env: { ...ENV, OMNISPACE_SYNC_HOOK_ENABLED: "" } });
  check(res.status === 404 && gh.calls.length === 0, "switched off (no OMNISPACE_SYNC_HOOK_ENABLED): 404, GitHub never called");
}
{
  const { res, gh } = await hook();
  const post = gh.calls.find((c) => c.opts.method === "POST");
  const sent = post && JSON.parse(post.opts.body);
  check(res.status === 202 && res.body.action === "load_requested" && res.body.org === "ZPU", "signed ZPU ping, nothing waiting: 202 load_requested");
  check(post && post.url === `https://api.github.com/repos/${DEFAULT_REPO}/actions/workflows/warehouse-sync.yml/dispatches`,
    "dispatches warehouse-sync.yml in this repository");
  check(sent && sent.ref === "main" && sent.inputs.command === "sync" && sent.inputs.settle_s === "90",
    "dispatch asks for a normal sync on main that waits 90 seconds first");
  check(post && post.opts.headers.Authorization === "Bearer github-token-for-tests", "dispatch uses the GitHub token from the environment");
  check(gh.calls[0].opts.method === "GET" && gh.calls[0].url.includes("/runs?per_page=20"), "looks at recent runs before dispatching");
}
for (const status of ["queued", "pending", "waiting", "requested"]) {
  const gh = fakeGitHub({ runs: [{ status: "completed" }, { status }] });
  const { res } = await hook({ gh });
  check(res.status === 202 && res.body.action === "already_waiting" && !gh.calls.some((c) => c.opts.method === "POST"),
    `a run already ${status}: no second dispatch (it will read this change anyway)`);
}
{
  const gh = fakeGitHub({ runs: [{ status: "in_progress" }, { status: "completed" }] });
  const { res } = await hook({ gh });
  check(res.body.action === "load_requested" && gh.calls.some((c) => c.opts.method === "POST"),
    "a run in progress (may have read past this change): dispatch one more; GitHub queues it behind the running one");
}
{
  const { res, gh } = await hook({ sig: header(Math.floor(NOW / 1000) - 301) });
  check(res.status === 401 && gh.calls.length === 0, "a ping signed 5 minutes and 1 second ago is refused (no replays)");
  const r2 = await hook({ sig: header(Math.floor(NOW / 1000) + 301) });
  check(r2.res.status === 401, "a ping dated 5 minutes ahead is refused");
  const r3 = await hook({ sig: header(Math.floor(NOW / 1000) - 299) });
  check(r3.res.status === 202, "a ping signed 4 minutes 59 seconds ago is accepted (clock drift allowance)");
}
{
  const tampered = BODY.replace("00:52", "00:53");
  const { res, gh } = await hook({ body: tampered, sig: header() });
  check(res.status === 401 && gh.calls.length === 0, "a body changed after signing is refused");
  const r2 = await hook({ sig: header(undefined, BODY, SECRET + "x") });
  check(r2.res.status === 401, "a ping signed with another secret is refused");
}
{
  const kpopBody = JSON.stringify({ org: "KPOP" });
  const { res, gh } = await hook({ body: kpopBody, sig: header(undefined, kpopBody) });
  check(res.status === 401 && gh.calls.length === 0, "a store with no secret configured (KPOP) is refused");
  const r2 = await hook({ env: { ...ENV, OMNISPACE_SYNC_HOOK_SECRET_ZPU: "too-short" }, sig: header(undefined, BODY, "too-short") });
  check(r2.res.status === 401, "a secret shorter than 32 characters counts as not configured");
  const lower = JSON.stringify({ org: "zpu" });
  const r3 = await hook({ body: lower, sig: header(undefined, lower) });
  check(r3.res.status === 401, "org codes must be upper case like the registry (zpu is refused)");
  const zpuSecretAsKpop = JSON.stringify({ org: "KPOP" });
  const r4 = await hook({ body: zpuSecretAsKpop, sig: header(undefined, zpuSecretAsKpop), env: { ...ENV, OMNISPACE_SYNC_HOOK_SECRET_KPOP: "k".repeat(40) } });
  check(r4.res.status === 401, "ZPU's secret cannot sign a ping for another store");
}
for (const bad of ["", "t=123", "v1=abc", `t=${Math.floor(NOW / 1000)}`, `t=abc,v1=${"0".repeat(64)}`,
                   `t=${Math.floor(NOW / 1000)},v1=${"0".repeat(63)}`, `t=1,t=2,v1=${"0".repeat(64)}`]) {
  check(parseSignatureHeader(bad) === null, `malformed signature header refused: "${bad.slice(0, 30)}"`);
}
check(parseSignatureHeader(null) === null && parseSignatureHeader("x".repeat(400)) === null, "missing or oversized header refused");
{
  const { res } = await hook({ sig: null });
  check(res.status === 401, "no signature header: 401");
}
{
  const big = JSON.stringify({ org: "ZPU", pad: "x".repeat(5000) });
  const { res, gh } = await hook({ body: big, sig: header(undefined, big) });
  check(res.status === 413 && gh.calls.length === 0, "a body over 4 KB is refused before any work");
}
{
  const { res, gh } = await hook({ body: "not json", sig: header(undefined, "not json") });
  check(res.status === 401 && gh.calls.length === 0, "a body that is not JSON is refused");
  check(readOrg('["ZPU"]') === null && readOrg('{"org":5}') === null && readOrg('{"org":"ZPU"}') === "ZPU", "org is read only from {\"org\": \"CODE\"}");
}
{
  const { res } = await hook({ env: { ...ENV, OMNISPACE_GITHUB_DISPATCH_TOKEN: "" } });
  check(res.status === 503 && res.body.reason === "dispatch_not_configured", "valid ping but no GitHub token: 503 dispatch_not_configured");
}
{
  const { res } = await hook({ gh: fakeGitHub({ dispatchStatus: 403 }) });
  check(res.status === 502 && res.body.reason === "github_dispatch_403", "GitHub refuses the dispatch: 502 with a short reason");
  const r2 = await hook({ gh: fakeGitHub({ listStatus: 401 }) });
  check(r2.res.status === 502 && r2.res.body.reason === "github_list_401" && !r2.gh.calls.some((c) => c.opts.method === "POST"),
    "GitHub refuses the run list: 502 and no dispatch");
}
{
  check(hookConfig({ OMNISPACE_SYNC_HOOK_SETTLE_S: "0" }).settleSeconds === 0, "settle 0 is allowed");
  check(hookConfig({ OMNISPACE_SYNC_HOOK_SETTLE_S: "301" }).settleSeconds === 90 && hookConfig({ OMNISPACE_SYNC_HOOK_SETTLE_S: "1.5" }).settleSeconds === 90,
    "settle outside 0-300 whole seconds falls back to 90");
  check(hookConfig({ OMNISPACE_GITHUB_REPO: "evil/repo/../x" }).repo === DEFAULT_REPO && hookConfig({ OMNISPACE_GITHUB_REPO: "a/b" }).repo === "a/b",
    "a malformed repository name falls back to the default");
  const r = await hook({ env: { ...ENV, OMNISPACE_SYNC_HOOK_SETTLE_S: "120" } });
  const post = r.gh.calls.find((c) => c.opts.method === "POST");
  check(JSON.parse(post.opts.body).inputs.settle_s === "120", "OMNISPACE_SYNC_HOOK_SETTLE_S reaches the dispatch");
}
{
  const v = verifySignature({ secret: SECRET, body: BODY, header: header(), nowSeconds: Math.floor(NOW / 1000) });
  check(v.ok === true, "verifySignature accepts a correct signature");
  check(hasWaitingRun([{ status: "completed" }, { status: "in_progress" }]) === false && hasWaitingRun(null) === false, "completed and in-progress runs are not waiting runs");
}
{
  const { res } = await hook({ gh: fakeGitHub({ dispatchStatus: 403 }) });
  check(!JSON.stringify(res.body).includes("github-token-for-tests") && !JSON.stringify(res.body).includes(SECRET), "answers never contain the token or the secret");
}

console.log(`SYNC_HOOK_RESULT ${pass}/${fail}`);
if (fail) process.exit(1);
