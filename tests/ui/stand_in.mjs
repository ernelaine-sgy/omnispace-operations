// LOCAL TEST STAND-IN for the central Supabase project's HTTP layer (Auth + PostgREST), used only by the UI tests.
//
// Real parts: the central PostgreSQL database with every migration (RLS, grants, SECURITY DEFINER RPCs, MFA gate),
// and the browser app itself (supabase-js talking HTTP). Imitated part: GoTrue and PostgREST. Every data request runs
// as `authenticated` (or `anon`) with request.jwt.claims set exactly like PostgREST does, so the DATABASE decides
// what each user may see or do. The stand-in never bypasses RLS and never uses a privileged role for user requests.
//
// Auth: password sign-in, refresh, logout, GET /user, and TOTP MFA (enroll -> challenge -> verify with real RFC 6238
// codes). Tokens are JWT-shaped (unsigned: local test only) and carry aal/amr like Supabase's.
// PostgREST subset: GET /rest/v1/<view>?select=&col=op.value&order=&limit=&offset= and POST /rest/v1/rpc/<fn>,
// profile headers (only `api` is exposed; set exposeApi=false to imitate decision D18 not yet done -> 406 PGRST106),
// SQLSTATE -> HTTP mapping (42501 -> 401/403, PTxxx -> xxx, P0001 -> 400, 42P01 -> 404).
import http from "node:http";
import { createHmac, randomBytes, randomUUID } from "node:crypto";
import QRCode from "qrcode";

const b64u = (o) => Buffer.from(typeof o === "string" ? o : JSON.stringify(o)).toString("base64url");
const IDENT = /^[a-z_][a-z0-9_]*$/;

// ---------------------------------------------------------------- TOTP (RFC 6238, SHA-1, 30 s, 6 digits)
const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
export function base32Decode(s) {
  let bits = "", out = [];
  for (const ch of s.replace(/=+$/, "").toUpperCase()) bits += B32.indexOf(ch).toString(2).padStart(5, "0");
  for (let i = 0; i + 8 <= bits.length; i += 8) out.push(parseInt(bits.slice(i, i + 8), 2));
  return Buffer.from(out);
}
const base32Encode = (buf) => { let bits = ""; for (const b of buf) bits += b.toString(2).padStart(8, "0"); let o = ""; for (let i = 0; i < bits.length; i += 5) o += B32[parseInt(bits.slice(i, i + 5).padEnd(5, "0"), 2)]; return o; };
export function totp(secret, t = Date.now()) {
  const ctr = Buffer.alloc(8); ctr.writeBigUInt64BE(BigInt(Math.floor(t / 30000)));
  const h = createHmac("sha1", base32Decode(secret)).update(ctr).digest();
  const o = h[h.length - 1] & 0xf;
  return String(((h.readUInt32BE(o) & 0x7fffffff) % 1_000_000)).padStart(6, "0");
}
const totpOk = (secret, code) => [-30000, 0, 30000].some((d) => totp(secret, Date.now() + d) === code);

// ---------------------------------------------------------------- server
/**
 * @param {import("postgres").Sql} sql  connection to the central database as postgres (only used to SET LOCAL ROLE
 *                                      authenticated/anon per request, and for auth.users lookups)
 * @param {{publishableKey: string, passwords: Record<string,string>, port?: number}} opts
 */
export async function startStandIn(sql, opts) {
  const state = { exposeApi: true, requests: [] };
  const sessions = new Map();   // access token -> { userId, aal, amr, refresh }
  const refreshes = new Map();  // refresh token -> { userId, aal, amr }
  const factors = new Map();    // userId -> [{ id, friendly_name, factor_type, status, secret, created_at, updated_at }]
  const challenges = new Map(); // challenge id -> factor id

  const userRow = async (id) => ({ created_at: "2026-12-01T00:00:00Z", ...(await sql`select id, email from auth.users where id = ${id}`)[0] });
  const userJson = async (id) => {
    const u = await userRow(id);
    return { id: u.id, aud: "authenticated", role: "authenticated", email: u.email, app_metadata: { provider: "email" }, user_metadata: {},
      created_at: u.created_at, factors: (factors.get(id) || []).map(({ secret, ...f }) => f) };
  };
  const issue = async (userId, aal, amr) => {
    const now = Math.floor(Date.now() / 1000), exp = now + 3600;
    const payload = { sub: userId, role: "authenticated", aud: "authenticated", aal, amr: amr.map((m) => ({ method: m, timestamp: now })), session_id: randomUUID(), iat: now, exp };
    const access = `${b64u({ alg: "none", typ: "JWT" })}.${b64u(payload)}.${randomBytes(16).toString("hex")}`;
    const refresh = randomBytes(18).toString("hex");
    sessions.set(access, { userId, aal, amr, payload }); refreshes.set(refresh, { userId, aal, amr });
    return { access_token: access, token_type: "bearer", expires_in: 3600, expires_at: exp, refresh_token: refresh, user: await userJson(userId) };
  };

  const send = (res, status, body) => {
    res.writeHead(status, { "Content-Type": "application/json; charset=utf-8" });
    res.end(body === undefined ? "" : JSON.stringify(body));
  };
  const authErr = (res, status, code, msg) => send(res, status, { code: status, error_code: code, msg, message: msg });

  async function handleAuth(req, res, path, body, bearer) {
    const sess = sessions.get(bearer);
    if (path === "/token" && req.method === "POST") {
      const grant = new URL(req.url, "http://x").searchParams.get("grant_type");
      if (grant === "password") {
        const u = (await sql`select id from auth.users where lower(email) = lower(${body.email ?? ""})`)[0];
        if (!u || opts.passwords[body.email?.toLowerCase()] !== body.password) return authErr(res, 400, "invalid_credentials", "Invalid login credentials");
        return send(res, 200, await issue(u.id, "aal1", ["password"]));
      }
      if (grant === "refresh_token") {
        const r = refreshes.get(body.refresh_token);
        if (!r) return authErr(res, 400, "refresh_token_not_found", "Invalid Refresh Token: Refresh Token Not Found");
        refreshes.delete(body.refresh_token);
        return send(res, 200, await issue(r.userId, r.aal, r.amr));
      }
      return authErr(res, 400, "unsupported_grant_type", "unsupported grant type");
    }
    if (!sess) return authErr(res, 403, "bad_jwt", "invalid JWT: unable to parse or verify signature");
    if (path === "/user" && req.method === "GET") return send(res, 200, await userJson(sess.userId));
    if (path === "/logout" && req.method === "POST") { sessions.delete(bearer); res.writeHead(204); return res.end(); }
    if (path === "/factors" && req.method === "POST") {
      if (body.factor_type !== "totp") return authErr(res, 422, "mfa_factor_type_unsupported", "only totp in the stand-in");
      const secret = base32Encode(randomBytes(20));
      const u = await userRow(sess.userId);
      const uri = `otpauth://totp/OmniSpace:${encodeURIComponent(u.email)}?secret=${secret}&issuer=OmniSpace`;
      const f = { id: randomUUID(), friendly_name: body.friendly_name || null, factor_type: "totp", status: "unverified", secret,
        created_at: new Date().toISOString(), updated_at: new Date().toISOString() };
      factors.set(sess.userId, [...(factors.get(sess.userId) || []), f]);
      const svg = await QRCode.toString(uri, { type: "svg", margin: 1 });
      return send(res, 200, { id: f.id, type: "totp", friendly_name: f.friendly_name, totp: { qr_code: svg, secret, uri } });
    }
    let m = path.match(/^\/factors\/([0-9a-f-]+)(\/challenge|\/verify)?$/);
    if (m) {
      const list = factors.get(sess.userId) || [], f = list.find((x) => x.id === m[1]);
      if (!f) return authErr(res, 404, "mfa_factor_not_found", "Factor not found");
      if (req.method === "DELETE" && !m[2]) { factors.set(sess.userId, list.filter((x) => x !== f)); return send(res, 200, { id: f.id }); }
      if (m[2] === "/challenge") { const id = randomUUID(); challenges.set(id, f.id); return send(res, 200, { id, type: "totp", expires_at: Math.floor(Date.now() / 1000) + 300 }); }
      if (m[2] === "/verify") {
        if (challenges.get(body.challenge_id) !== f.id) return authErr(res, 422, "mfa_challenge_expired", "Challenge not found");
        challenges.delete(body.challenge_id);
        if (!totpOk(f.secret, String(body.code ?? ""))) return authErr(res, 422, "mfa_verification_failed", "Invalid TOTP code entered");
        f.status = "verified"; f.updated_at = new Date().toISOString();
        sessions.delete(bearer);
        return send(res, 200, await issue(sess.userId, "aal2", [...sess.amr, "totp"]));
      }
    }
    return authErr(res, 404, "not_found", `stand-in: ${req.method} /auth/v1${path} not implemented`);
  }

  // A data request as PostgREST runs it: one transaction, role switched, claims set, the database decides.
  async function asUser(claims, fn) {
    return sql.begin(async (tx) => {
      await tx.unsafe(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
      await tx.unsafe(`set local role ${claims.role === "authenticated" ? "authenticated" : "anon"}`);
      return fn(tx);
    });
  }
  const pgError = (res, e, role) => {
    const c = e.code ?? "";
    const st = c === "42501" ? (role === "anon" ? 401 : 403) : /^PT\d{3}$/.test(c) ? Number(c.slice(2)) : c === "P0001" ? 400
      : c === "42P01" || c === "42883" ? 404 : /^23/.test(c) ? 409 : /^22/.test(c) ? 400 : 500;
    return send(res, st, { code: c, message: e.message, details: e.detail ?? null, hint: e.hint ?? null });
  };

  function parseFilter(col, raw, params) {
    if (!IDENT.test(col)) throw Object.assign(new Error(`bad column ${col}`), { code: "PGRST100" });
    const m = raw.match(/^(not\.)?(eq|neq|gt|gte|lt|lte|in|is)\.(.*)$/s);
    if (!m) throw Object.assign(new Error(`bad filter ${col}=${raw}`), { code: "PGRST100" });
    const [, neg, op, val] = m, q = `"${col}"`;
    let expr;
    if (op === "in") {
      const items = (val.match(/^\((.*)\)$/s)?.[1] ?? "").match(/"(?:[^"\\]|\\.)*"|[^,]+/g) || [];
      const ph = items.map((it) => { params.push(it.startsWith('"') ? JSON.parse(it) : it); return `$${params.length}`; });
      expr = ph.length ? `${q} in (${ph.join(",")})` : "false";
    } else if (op === "is") {
      if (!["null", "true", "false"].includes(val)) throw Object.assign(new Error("bad is"), { code: "PGRST100" });
      expr = `${q} is ${val}`;
    } else {
      params.push(val);
      expr = `${q} ${{ eq: "=", neq: "<>", gt: ">", gte: ">=", lt: "<", lte: "<=" }[op]} $${params.length}`;
    }
    return neg ? `not (${expr})` : expr;
  }

  async function handleRest(req, res, path, body, claims) {
    const profile = req.method === "GET" ? req.headers["accept-profile"] : req.headers["content-profile"];
    if (!state.exposeApi || (profile && profile !== "api")) {
      return send(res, 406, { code: "PGRST106", message: `The schema must be one of the following: ${state.exposeApi ? "api" : "public, graphql_public"}`, details: null, hint: null });
    }
    const url = new URL(req.url, "http://x");
    const rpc = path.match(/^\/rpc\/([a-z_][a-z0-9_]*)$/);
    try {
      if (rpc && req.method === "POST") {
        const fn = rpc[1];
        const meta = (await sql`select p.proretset, format_type(p.prorettype, null) as rt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                where n.nspname = 'api' and p.proname = ${fn}`)[0];
        if (!meta) return send(res, 404, { code: "PGRST202", message: `Could not find the function api.${fn} in the schema cache`, details: null, hint: null });
        const args = Object.entries(body || {}), params = [];
        for (const [k] of args) if (!IDENT.test(k)) return send(res, 400, { code: "PGRST100", message: `bad argument ${k}` });
        const call = `api."${fn}"(${args.map(([k, v]) => { // keep JSON booleans/numbers as JS values: postgres.js serializes a boolean parameter from true/false only
          params.push(v === null || typeof v === "boolean" || typeof v === "number" ? v : typeof v === "object" ? JSON.stringify(v) : String(v)); return `"${k}" => $${params.length}`; }).join(", ")})`;
        const out = await asUser(claims, (tx) => tx.unsafe(
          meta.proretset ? `select coalesce(json_agg(t), '[]'::json) as r from ${call} t`
            : meta.rt === "void" ? `select ${call} is null as r` : `select to_json(${call}) as r`, params));
        if (meta.rt === "void" && !meta.proretset) { res.writeHead(204); return res.end(); }
        return send(res, 200, out[0].r);
      }
      const view = path.match(/^\/([a-z_][a-z0-9_]*)$/);
      if (!view || req.method !== "GET") return send(res, 404, { code: "PGRST000", message: `stand-in: ${req.method} ${path} not implemented` });
      const exists = (await sql`select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'api' and c.relname = ${view[1]} and c.relkind in ('v','r','m')`).length;
      if (!exists) return send(res, 404, { code: "PGRST205", message: `Could not find the table 'api.${view[1]}' in the schema cache`, details: null, hint: null });
      const params = [], where = [];
      let cols = "*", order = [], limit = null, offset = null;
      for (const [k, v] of url.searchParams) {
        if (k === "select") { cols = v === "*" ? "*" : v.split(",").map((c) => { if (!IDENT.test(c.trim())) throw Object.assign(new Error(`bad select ${c}`), { code: "PGRST100" }); return `"${c.trim()}"`; }).join(","); }
        else if (k === "order") order = v.split(",").map((o) => { const [c, dir = "asc", nulls] = o.split("."); if (!IDENT.test(c) || !["asc", "desc"].includes(dir)) throw Object.assign(new Error(`bad order ${o}`), { code: "PGRST100" }); return `"${c}" ${dir}${nulls === "nullsfirst" ? " nulls first" : nulls === "nullslast" ? " nulls last" : ""}`; });
        else if (k === "limit") limit = Math.max(0, parseInt(v, 10) || 0);
        else if (k === "offset") offset = Math.max(0, parseInt(v, 10) || 0);
        else where.push(parseFilter(k, v, params));
      }
      const range = (req.headers["range"] || "").match(/^(\d+)-(\d+)$/);
      if (range) { offset = Number(range[1]); limit = Number(range[2]) - Number(range[1]) + 1; }
      const text = `select coalesce(json_agg(t), '[]'::json) as r from (select ${cols} from api."${view[1]}"${where.length ? " where " + where.join(" and ") : ""}`
        + `${order.length ? " order by " + order.join(", ") : ""}${limit !== null ? ` limit ${limit}` : ""}${offset ? ` offset ${offset}` : ""}) t`;
      const out = await asUser(claims, (tx) => tx.unsafe(text, params));
      return send(res, 200, out[0].r);
    } catch (e) {
      if (e.code === "PGRST100") return send(res, 400, { code: e.code, message: e.message, details: null, hint: null });
      return pgError(res, e, claims.role);
    }
  }

  const srv = http.createServer(async (req, res) => {
    res.setHeader("Access-Control-Allow-Origin", req.headers.origin || "*");
    res.setHeader("Access-Control-Allow-Headers", req.headers["access-control-request-headers"] || "*");
    res.setHeader("Access-Control-Allow-Methods", "GET,POST,PATCH,DELETE,OPTIONS");
    res.setHeader("Access-Control-Expose-Headers", "Content-Range");
    if (req.method === "OPTIONS") { res.writeHead(204); return res.end(); }
    let raw = ""; for await (const c of req) raw += c;
    const url = new URL(req.url, "http://x");
    state.requests.push(`${req.method} ${url.pathname}`);
    try {
      if (url.pathname.startsWith("/__control/")) return control(req, res, url.pathname.slice(11), raw ? JSON.parse(raw) : {});
      if (req.headers["apikey"] !== opts.publishableKey) return send(res, 401, { message: "Invalid API key" });
      const bearer = (req.headers["authorization"] ?? "").replace(/^Bearer /, "");
      const body = raw ? JSON.parse(raw) : {};
      if (url.pathname.startsWith("/auth/v1")) return await handleAuth(req, res, url.pathname.slice(8), body, bearer);
      if (url.pathname.startsWith("/rest/v1")) {
        let claims = { role: "anon" };
        if (bearer && bearer !== opts.publishableKey) {
          const s = sessions.get(bearer);
          if (!s) return send(res, 401, { code: "PGRST301", message: "JWT expired or invalid", details: null, hint: null });
          claims = s.payload;
        }
        return await handleRest(req, res, url.pathname.slice(8), body, claims);
      }
      return send(res, 404, { message: "not found" });
    } catch (e) {
      return send(res, 500, { message: `stand-in error: ${e.message}` });
    }
  });

  // Test-only control channel (not part of Supabase): toggle D18 imitation, read factor secrets for the TOTP test.
  const controls = {};
  function control(req, res, what, body) {
    if (what === "expose-api") { state.exposeApi = Boolean(body.value); return send(res, 200, { exposeApi: state.exposeApi }); }
    if (what === "requests") return send(res, 200, state.requests);
    if (controls[what]) return Promise.resolve(controls[what](body)).then((r) => send(res, 200, r ?? {}), (e) => send(res, 500, { message: e.message }));
    return send(res, 404, { message: "unknown control" });
  }

  await new Promise((r) => srv.listen(opts.port ?? 0, "127.0.0.1", r));
  return { port: srv.address().port, state, controls, close: () => new Promise((r) => srv.close(r)) };
}
