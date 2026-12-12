import { getSupabase } from "../../../lib/supabase";

export const dynamic = "force-dynamic";

export async function GET() {
  try {
    const supabase = getSupabase();
    const { error } = await supabase.auth.getSession();
    return Response.json({ ok: !error, error: error ? error.message : null });
  } catch (e) {
    return Response.json({ ok: false, error: e.message }, { status: 500 });
  }
}
