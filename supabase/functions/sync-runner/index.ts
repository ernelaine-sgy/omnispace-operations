// Supabase Edge Function entry (Deno). Started by pg_cron every 5 minutes (supabase/deploy/schedule_sync_runner.sql)
// with a shared invocation token, or by hand by an operator. All logic is in runner.ts, tested locally under Node.
// NOT executed locally: this file is the only part of the runner that is Deno-specific (Deno.serve, Deno.env).
//
// Environment (Edge Function secrets; never in the repo):
//   SUPABASE_DB_URL     provided by Supabase to Edge Functions (server side only)
//   SYNC_RUNNER_TOKEN   long random value; the same value is stored in Vault for the pg_cron job
import postgres from "npm:postgres@3.4.5";
import { DEFAULTS, runOnce } from "./runner.ts";
import { workerDb } from "./db.ts";

function sameSecret(a: string, b: string): boolean {     // constant-time comparison
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

Deno.serve(async (req: Request) => {
  const expected = Deno.env.get("SYNC_RUNNER_TOKEN") ?? "";
  const given = (req.headers.get("Authorization") ?? "").replace(/^Bearer /, "");
  if (req.method !== "POST" || expected.length < 32 || !sameSecret(given, expected)) {
    return new Response(JSON.stringify({ error: "forbidden" }), { status: 403, headers: { "Content-Type": "application/json" } });
  }
  const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 1 });
  try {
    const summary = await runOnce(workerDb(sql), {
      ...DEFAULTS, fetchImpl: fetch, sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
    });
    return new Response(JSON.stringify(summary), { headers: { "Content-Type": "application/json" } });
  } catch (e) {
    console.error("sync-runner failed", e instanceof Error ? e.name : "error");   // no message: it could echo data
    return new Response(JSON.stringify({ error: "runner failed" }), { status: 500, headers: { "Content-Type": "application/json" } });
  } finally {
    await sql.end();
  }
});
