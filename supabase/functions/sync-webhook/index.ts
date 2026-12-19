// Supabase Edge Function: sync-webhook
// Supports BOTH:
//   1. ZPU's original signed 010 batched format:
//      Headers: Content-Type, apikey
//      Body: { "payload": "<JSON text>", "signature": "t=<unix>,v1=<hex>" }
//   2. Direct Bearer format:
//      Header: Authorization: Bearer <SYNC_WEBHOOK_TOKEN>
//      Body: { "org_code": "ZPU", "entity": "order_lines", "event_id": "...", "payload": {...} }

import postgres from "https://deno.land/x/postgresjs@v3.4.4/mod.js";

const VALID_ENTITIES = new Set([
  "products",
  "order_lines",
  "returns",
  "expenses",
  "targets",
  "inventory_snapshots",
]);

function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(message));
  return Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function verifySignedPayload(rawPayload: string, sigHeader: string, secret: string): Promise<boolean> {
  const parts = Object.fromEntries(
    sigHeader.split(",").map((kv) => {
      const idx = kv.indexOf("=");
      return idx > 0 ? [kv.slice(0, idx).trim(), kv.slice(idx + 1).trim()] : ["", ""];
    }),
  );
  const t = parts.t || "";
  const v1 = (parts.v1 || "").toLowerCase();
  if (!t || !v1 || !secret) return false;

  // Accept standard Stripe-style `${t}.${rawPayload}` or rawPayload-only HMAC.
  const expectedWithTs = await hmacSha256Hex(secret, `${t}.${rawPayload}`);
  if (constantTimeEqual(v1, expectedWithTs)) return true;
  const expectedRaw = await hmacSha256Hex(secret, rawPayload);
  return constantTimeEqual(v1, expectedRaw);
}

type NormalizedEvent = { orgCode: string; entity: string; eventId: string; payload: unknown };

function normalizeEvents(parsed: Record<string, unknown>, fallbackOrg = "ZPU"): NormalizedEvent[] {
  const orgCode = String(parsed.org_code || parsed.organization || parsed.org || fallbackOrg).trim().toUpperCase();
  const events: NormalizedEvent[] = [];

  // Batched object: { org_code: "ZPU", events: [...] } or { order_lines: [...], products: [...] }
  if (Array.isArray(parsed.events)) {
    for (const item of parsed.events as Record<string, unknown>[]) {
      const entity = String(item.entity || "").trim();
      if (VALID_ENTITIES.has(entity)) {
        events.push({
          orgCode: String(item.org_code || item.organization || orgCode).trim().toUpperCase(),
          entity,
          eventId: String(item.event_id || item.idempotency_key || crypto.randomUUID()).trim(),
          payload: item.payload ?? item,
        });
      }
    }
    return events;
  }

  // Batched by entity key: { org_code: "ZPU", order_lines: [...], products: [...] }
  let foundEntityBatch = false;
  for (const key of VALID_ENTITIES) {
    if (key in parsed && parsed[key] != null) {
      foundEntityBatch = true;
      const val = parsed[key];
      const rows = Array.isArray(val) ? val : [val];
      rows.forEach((row, idx) => {
        const r = (row && typeof row === "object" ? row : { value: row }) as Record<string, unknown>;
        const eid = String(r.event_id || r.source_order_line_id || r.source_product_id || r.id || `${Date.now()}-${idx}`).trim();
        events.push({ orgCode, entity: key, eventId: eid, payload: r });
      });
    }
  }
  if (foundEntityBatch) return events;

  // Single event: { org_code, entity, event_id, payload }
  const entity = String(parsed.entity || "").trim();
  if (orgCode && VALID_ENTITIES.has(entity)) {
    events.push({
      orgCode,
      entity,
      eventId: String(parsed.event_id || parsed.idempotency_key || crypto.randomUUID()).trim(),
      payload: parsed.payload ?? parsed,
    });
  }
  return events;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return Response.json({ error: "Method not allowed" }, { status: 405 });
  }

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return Response.json({ error: "Invalid JSON" }, { status: 400 });
  }

  const expectedToken = Deno.env.get("SYNC_WEBHOOK_TOKEN") || "";
  const signingSecret = Deno.env.get("SYNC_WEBHOOK_SIGNING_SECRET") || expectedToken;
  const auth = req.headers.get("authorization") || "";
  const bearerToken = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";

  let parsedPayload: Record<string, unknown>;

  if (typeof body.payload === "string" && typeof body.signature === "string") {
    // Original signed 010 format
    const ok = await verifySignedPayload(body.payload, body.signature, signingSecret);
    if (!ok) {
      return Response.json({ error: "Invalid HMAC signature" }, { status: 401 });
    }
    try {
      parsedPayload = JSON.parse(body.payload);
    } catch {
      return Response.json({ error: "Invalid JSON inside signed payload" }, { status: 400 });
    }
  } else {
    // Bearer token format
    if (!expectedToken || !bearerToken || !constantTimeEqual(bearerToken, expectedToken)) {
      return Response.json({ error: "Unauthorized" }, { status: 401 });
    }
    parsedPayload = body;
  }

  const events = normalizeEvents(parsedPayload);
  if (!events.length) {
    return Response.json({ error: "No valid org_code/entity events found" }, { status: 400 });
  }

  const dbUrl = Deno.env.get("SUPABASE_DB_URL");
  if (!dbUrl) {
    return Response.json({ error: "SUPABASE_DB_URL missing" }, { status: 500 });
  }

  const sql = postgres(dbUrl, { max: 1, prepare: false });
  try {
    const results = await sql.begin(async (tx) => {
      await tx.unsafe("set local role omnispace_worker");
      const out = [];
      for (const ev of events) {
        const rows = await tx`
          select integration.ingest_webhook_event(
            ${ev.orgCode},
            ${ev.entity},
            ${ev.eventId},
            ${tx.json(ev.payload as Record<string, unknown>)}
          ) as res
        `;
        out.push(rows[0]?.res);
      }
      return out;
    });

    return Response.json({ ok: true, count: results.length, results }, { status: 202 });
  } catch (err) {
    const msg = err instanceof Error ? err.message : "Webhook error";
    return Response.json({ ok: false, error: msg }, { status: 500 });
  } finally {
    await sql.end({ timeout: 5 });
  }
});
