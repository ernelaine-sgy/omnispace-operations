// Supabase Edge Function: sync-webhook
// Receives real-time push events from organization pg_net triggers (omnispace_rt_*),
// verifies the shared bearer token, stores the event idempotently in integration.webhook_inbox,
// and marks the organization immediately due for sync-runner.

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

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return Response.json({ error: "Method not allowed" }, { status: 405 });
  }

  const expectedToken = Deno.env.get("SYNC_WEBHOOK_TOKEN") || "";
  const auth = req.headers.get("authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";

  if (!expectedToken || !token || !constantTimeEqual(token, expectedToken)) {
    return Response.json({ error: "Unauthorized" }, { status: 401 });
  }

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return Response.json({ error: "Invalid JSON" }, { status: 400 });
  }

  const orgCode = String(body.org_code || body.organization || "").trim().toUpperCase();
  const entity = String(body.entity || "").trim();
  const eventId = String(body.event_id || body.idempotency_key || crypto.randomUUID()).trim();
  const payload = body.payload ?? body;

  if (!orgCode || !VALID_ENTITIES.has(entity)) {
    return Response.json({ error: "Valid org_code and entity are required" }, { status: 400 });
  }

  const dbUrl = Deno.env.get("SUPABASE_DB_URL");
  if (!dbUrl) {
    return Response.json({ error: "SUPABASE_DB_URL missing" }, { status: 500 });
  }

  const sql = postgres(dbUrl, { max: 1, prepare: false });
  try {
    const result = await sql.begin(async (tx) => {
      await tx.unsafe("set local role omnispace_worker");
      const rows = await tx`
        select integration.ingest_webhook_event(
          ${orgCode},
          ${entity},
          ${eventId},
          ${tx.json(payload as Record<string, unknown>)}
        ) as res
      `;
      return rows[0]?.res;
    });

    return Response.json({ ok: true, ...result }, { status: 202 });
  } catch (err) {
    const msg = err instanceof Error ? err.message : "Webhook error";
    return Response.json({ ok: false, error: msg }, { status: 500 });
  } finally {
    await sql.end({ timeout: 5 });
  }
});
