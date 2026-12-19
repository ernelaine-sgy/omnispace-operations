// "Something changed" pings from a store, turned into an early warehouse load.
//
// A store's database calls POST /api/sync-hook when its products, stock, orders, returns or expenses change. The
// ping carries no business data: it only says which store changed. This module checks that the ping is signed with
// that store's shared secret, then asks GitHub to start the warehouse-sync workflow now instead of waiting for the
// next scheduled run. The data itself still comes the usual way: the loader signs in to the store's gateway, reads
// the changed records, and central-sync copies them into the central warehouse after the load.
//
// Signature (same idea as Stripe's): header  x-omnispace-signature: t=<unix seconds>,v1=<hex HMAC-SHA256>
// where the HMAC is computed over "<t>.<raw request body>" with the store's secret. Pings older or newer than five
// minutes are refused, so a copied ping cannot be replayed later.
//
// Environment (Vercel project settings). Nothing happens until OMNISPACE_SYNC_HOOK_ENABLED is "true":
//   OMNISPACE_SYNC_HOOK_ENABLED        "true" to accept pings (otherwise the route answers 404)
//   OMNISPACE_SYNC_HOOK_SECRET_<ORG>   one secret per store, at least 32 characters (e.g. ..._SECRET_ZPU)
//   OMNISPACE_GITHUB_DISPATCH_TOKEN    fine-grained GitHub token for this repository only, "Actions: read and write"
//   OMNISPACE_GITHUB_REPO              owner/name, default ernelaine-sgy/omnispace-operations
//   OMNISPACE_SYNC_HOOK_SETTLE_S       seconds the load waits before reading, default 90 (0 to 300). Each store's
//                                      gateway only hands out changes older than 60 seconds, so a load that starts
//                                      at once would miss the change that triggered it.

import { createHmac, timingSafeEqual } from "node:crypto";

export const WORKFLOW_FILE = "warehouse-sync.yml";
export const DEFAULT_REPO = "ernelaine-sgy/omnispace-operations";
export const TOLERANCE_S = 300;
export const MAX_BODY_BYTES = 4096;
export const MIN_SECRET_LENGTH = 32;
// Runs that have not started yet. A load that has not started will read everything changed before it starts,
// so a second one would add nothing.
export const WAITING_STATUSES = new Set(["queued", "pending", "waiting", "requested"]);

const ORG_RE = /^[A-Z][A-Z0-9]{1,9}$/;
const REPO_RE = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;

export function hookConfig(env = {}) {
  const settleRaw = env.OMNISPACE_SYNC_HOOK_SETTLE_S;
  let settle = settleRaw == null || settleRaw === "" ? 90 : Number(settleRaw);
  if (!Number.isInteger(settle) || settle < 0 || settle > 300) settle = 90;
  const repo = env.OMNISPACE_GITHUB_REPO || DEFAULT_REPO;
  return {
    enabled: env.OMNISPACE_SYNC_HOOK_ENABLED === "true",
    token: env.OMNISPACE_GITHUB_DISPATCH_TOKEN || "",
    repo: REPO_RE.test(repo) ? repo : DEFAULT_REPO,
    settleSeconds: settle,
    secretFor(org) {
      if (!ORG_RE.test(org || "")) return null;
      const s = env[`OMNISPACE_SYNC_HOOK_SECRET_${org}`];
      return typeof s === "string" && s.length >= MIN_SECRET_LENGTH ? s : null;
    },
  };
}

export function parseSignatureHeader(header) {
  if (typeof header !== "string" || header.length > 300) return null;
  const parts = {};
  for (const piece of header.split(",")) {
    const i = piece.indexOf("=");
    if (i <= 0) return null;
    const k = piece.slice(0, i).trim();
    const v = piece.slice(i + 1).trim();
    if (k in parts) return null;
    parts[k] = v;
  }
  if (!/^\d{9,11}$/.test(parts.t || "") || !/^[0-9a-f]{64}$/.test(parts.v1 || "")) return null;
  return { t: Number(parts.t), v1: parts.v1 };
}

export function sign(secret, t, body) {
  return createHmac("sha256", secret).update(`${t}.${body}`, "utf8").digest("hex");
}

export function verifySignature({ secret, body, header, nowSeconds, toleranceSeconds = TOLERANCE_S }) {
  const sig = parseSignatureHeader(header);
  if (!sig) return { ok: false, reason: "bad_signature_header" };
  if (Math.abs(nowSeconds - sig.t) > toleranceSeconds) return { ok: false, reason: "stale" };
  const want = Buffer.from(sign(secret, sig.t, body), "hex");
  const got = Buffer.from(sig.v1, "hex");
  if (want.length !== got.length || !timingSafeEqual(want, got)) return { ok: false, reason: "bad_signature" };
  return { ok: true };
}

// The org is read before the signature is checked only to choose which secret to check it with; nothing else in
// the body is used.
export function readOrg(body) {
  try {
    const doc = JSON.parse(body);
    if (doc && typeof doc === "object" && !Array.isArray(doc) && typeof doc.org === "string" && ORG_RE.test(doc.org)) {
      return doc.org;
    }
  } catch {
    /* not JSON */
  }
  return null;
}

export function hasWaitingRun(runs) {
  return (runs || []).some((r) => WAITING_STATUSES.has(r && r.status));
}

function githubHeaders(token) {
  return {
    Authorization: `Bearer ${token}`,
    Accept: "application/vnd.github+json",
    "X-GitHub-Api-Version": "2022-11-28",
    "User-Agent": "omnispace-sync-hook",
  };
}

export async function listRecentRuns(fetchImpl, cfg) {
  const url = `https://api.github.com/repos/${cfg.repo}/actions/workflows/${WORKFLOW_FILE}/runs?per_page=20`;
  const res = await fetchImpl(url, { method: "GET", headers: githubHeaders(cfg.token) });
  if (!res.ok) throw new Error(`github_list_${res.status}`);
  const doc = await res.json();
  return Array.isArray(doc?.workflow_runs) ? doc.workflow_runs : [];
}

export async function dispatchLoad(fetchImpl, cfg) {
  const url = `https://api.github.com/repos/${cfg.repo}/actions/workflows/${WORKFLOW_FILE}/dispatches`;
  const res = await fetchImpl(url, {
    method: "POST",
    headers: { ...githubHeaders(cfg.token), "Content-Type": "application/json" },
    body: JSON.stringify({ ref: "main", inputs: { command: "sync", settle_s: String(cfg.settleSeconds) } }),
  });
  if (res.status !== 204) throw new Error(`github_dispatch_${res.status}`);
}

// Returns { status, body } for the route to send. Error answers name a short reason and never echo the request.
export async function handleSyncHook({ body, signatureHeader, env, fetchImpl, nowMs }) {
  const cfg = hookConfig(env);
  if (!cfg.enabled) return { status: 404, body: { ok: false, reason: "not_found" } };
  if (typeof body !== "string" || Buffer.byteLength(body, "utf8") > MAX_BODY_BYTES) {
    return { status: 413, body: { ok: false, reason: "too_large" } };
  }
  const org = readOrg(body);
  const secret = org ? cfg.secretFor(org) : null;
  if (!secret) return { status: 401, body: { ok: false, reason: "unauthorized" } };
  const check = verifySignature({ secret, body, header: signatureHeader, nowSeconds: Math.floor(nowMs / 1000) });
  if (!check.ok) return { status: 401, body: { ok: false, reason: "unauthorized" } };
  if (!cfg.token) return { status: 503, body: { ok: false, reason: "dispatch_not_configured" } };
  try {
    const runs = await listRecentRuns(fetchImpl, cfg);
    if (hasWaitingRun(runs)) return { status: 202, body: { ok: true, org, action: "already_waiting" } };
    await dispatchLoad(fetchImpl, cfg);
    return { status: 202, body: { ok: true, org, action: "load_requested", settle_s: cfg.settleSeconds } };
  } catch (e) {
    return { status: 502, body: { ok: false, reason: String(e && e.message).replace(/[^a-z0-9_]/gi, "").slice(0, 40) } };
  }
}
