import { createClient } from "@supabase/supabase-js";

export const dynamic = "force-dynamic";

async function authorizeSuperAdmin(req) {
  const authHeader = req.headers.get("authorization") || "";
  const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  if (!token) {
    return { error: Response.json({ error: "Missing session token." }, { status: 401 }) };
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY;

  if (!url || !anonKey) {
    return { error: Response.json({ error: "Supabase URL/key not configured." }, { status: 500 }) };
  }

  const callerClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false },
  });
  const { data: whoami, error: whoErr } = await callerClient.schema("api").rpc("whoami");
  if (whoErr || !whoami?.authenticated || !whoami?.is_active || whoami?.role !== "super_admin") {
    return { error: Response.json({ error: "Forbidden: active Super Admin required." }, { status: 403 }) };
  }

  if (!serviceKey) {
    return {
      error: Response.json(
        { error: "Add SUPABASE_SERVICE_ROLE_KEY (server env var) in .env.local or Vercel to manage users from the app." },
        { status: 503 },
      ),
    };
  }

  return { url, serviceKey, callerClient, adminClient: createClient(url, serviceKey, { auth: { persistSession: false } }) };
}

export async function POST(req) {
  try {
    const auth = await authorizeSuperAdmin(req);
    if (auth.error) return auth.error;
    const { callerClient, adminClient } = auth;

    const body = await req.json();
    const email = String(body.email || "").trim().toLowerCase();
    const password = String(body.password || "");
    const fullName = String(body.full_name || "").trim();
    const role = String(body.role || "executive");
    const activate = body.is_active !== false;

    if (!email || !email.includes("@")) {
      return Response.json({ error: "Valid email is required." }, { status: 400 });
    }
    if (password.length < 8) {
      return Response.json({ error: "Password must be at least 8 characters." }, { status: 400 });
    }
    if (!["executive", "super_admin"].includes(role)) {
      return Response.json({ error: "Invalid role." }, { status: 400 });
    }

    const { data: created, error: createErr } = await adminClient.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: fullName ? { full_name: fullName } : {},
    });
    if (createErr) {
      return Response.json({ error: createErr.message }, { status: 400 });
    }

    const newUserId = created.user?.id;
    if (newUserId) {
      const { error: roleErr } = await callerClient.schema("api").rpc("admin_set_user_role", {
        p_user: newUserId,
        p_role: role,
        p_org_code: null,
      });
      if (roleErr) return Response.json({ error: roleErr.message }, { status: 400 });

      if (activate) {
        const { error: actErr } = await callerClient.schema("api").rpc("admin_set_user_active", {
          p_user: newUserId,
          p_active: true,
        });
        if (actErr) return Response.json({ error: actErr.message }, { status: 400 });
      }
    }

    return Response.json({ ok: true, id: newUserId, email });
  } catch (err) {
    return Response.json({ error: err?.message || "Could not create user." }, { status: 500 });
  }
}

export async function PATCH(req) {
  try {
    const auth = await authorizeSuperAdmin(req);
    if (auth.error) return auth.error;
    const { adminClient } = auth;

    const body = await req.json();
    const userId = String(body.userId || "").trim();
    const password = String(body.password || "");

    if (!userId) {
      return Response.json({ error: "User ID is required." }, { status: 400 });
    }
    if (password.length < 8) {
      return Response.json({ error: "Password must be at least 8 characters." }, { status: 400 });
    }

    const { error: updErr } = await adminClient.auth.admin.updateUserById(userId, { password });
    if (updErr) {
      return Response.json({ error: updErr.message }, { status: 400 });
    }

    return Response.json({ ok: true, id: userId });
  } catch (err) {
    return Response.json({ error: err?.message || "Could not reset password." }, { status: 500 });
  }
}
