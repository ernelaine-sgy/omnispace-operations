// POST /api/sync-hook: a store says "my data changed"; start a warehouse load now. See lib/syncHook.js.
import { handleSyncHook } from "../../../lib/syncHook";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function POST(request) {
  const body = await request.text();
  const { status, body: answer } = await handleSyncHook({
    body,
    signatureHeader: request.headers.get("x-omnispace-signature"),
    env: process.env,
    fetchImpl: fetch,
    nowMs: Date.now(),
  });
  return Response.json(answer, { status, headers: { "Cache-Control": "no-store" } });
}
