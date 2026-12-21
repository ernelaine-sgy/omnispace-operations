import { createClient } from "@supabase/supabase-js";

export const dynamic = "force-dynamic";

const ALLOWED_WORKFLOWS = [
  { id: "warehouse-sync.yml", name: "Warehouse Sync", description: "Pull latest data from PSG, ZPU, and KPOP into the warehouse." },
  { id: "central-sync.yml", name: "Central Sync", description: "Copy warehouse tables into the central reporting database." },
  { id: "forecast-job.yml", name: "Forecast Job", description: "Generate 14-day demand projections and reorder recommendations." },
];

async function verifySuperAdmin(req) {
  const authHeader = req.headers.get("authorization") || "";
  const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  if (!token) return { error: Response.json({ error: "Missing session token." }, { status: 401 }) };

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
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
  return { ok: true, callerClient };
}

// Every dispatch runs the workflow as it is on main: a branch's code must never run with production secrets
// (system review G-04). The request body cannot choose the branch.
const DISPATCH_REF = "main";

// Records the dispatch in the audit log with the Super Admin's own session (migration 58). Returns false if it could
// not be recorded, so the screen can say so.
async function auditDispatch(callerClient, workflowId, result) {
  try {
    const { error } = await callerClient
      .schema("api")
      .rpc("log_workflow_dispatch", { p_workflow: workflowId, p_ref: DISPATCH_REF, p_result: result });
    return !error;
  } catch {
    return false;
  }
}

function githubConfig() {
  const ghToken = process.env.GITHUB_ACTIONS_TOKEN || "";
  const repo = process.env.GITHUB_REPO || "ernelaine-sgy/omnispace-operations";
  return { ghToken, repo };
}

export async function GET(req) {
  const auth = await verifySuperAdmin(req);
  if (auth.error) return auth.error;

  const { ghToken, repo } = githubConfig();
  if (!ghToken) {
    return Response.json({
      configured: false,
      repo,
      workflows: ALLOWED_WORKFLOWS.map((w) => ({ ...w, latestRun: null })),
    });
  }

  const headers = {
    Authorization: `Bearer ${ghToken}`,
    Accept: "application/vnd.github+json",
    "X-GitHub-Api-Version": "2022-11-28",
  };

  const results = await Promise.all(
    ALLOWED_WORKFLOWS.map(async (wf) => {
      try {
        const res = await fetch(`https://api.github.com/repos/${repo}/actions/workflows/${wf.id}/runs?per_page=1`, {
          headers,
          cache: "no-store",
        });
        if (!res.ok) return { ...wf, latestRun: null, fetchError: `HTTP ${res.status}` };
        const json = await res.json();
        const r = json.workflow_runs?.[0] || null;
        return {
          ...wf,
          latestRun: r
            ? {
                id: r.id,
                status: r.status,
                conclusion: r.conclusion,
                created_at: r.created_at,
                updated_at: r.updated_at,
                html_url: r.html_url,
                head_branch: r.head_branch,
              }
            : null,
        };
      } catch (err) {
        return { ...wf, latestRun: null, fetchError: err.message };
      }
    }),
  );

  return Response.json({ configured: true, repo, workflows: results });
}

export async function POST(req) {
  const auth = await verifySuperAdmin(req);
  if (auth.error) return auth.error;

  const { ghToken, repo } = githubConfig();
  if (!ghToken) {
    return Response.json(
      { error: "Add GITHUB_ACTIONS_TOKEN (server env var with Actions: Read & Write) in .env.local or Vercel." },
      { status: 503 },
    );
  }

  const body = await req.json().catch(() => ({}));
  const workflowId = String(body?.workflowId || "").trim();
  const ref = DISPATCH_REF;

  if (!ALLOWED_WORKFLOWS.some((w) => w.id === workflowId)) {
    return Response.json({ error: "Unsupported workflow." }, { status: 400 });
  }

  const res = await fetch(`https://api.github.com/repos/${repo}/actions/workflows/${workflowId}/dispatches`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${ghToken}`,
      Accept: "application/vnd.github+json",
      "Content-Type": "application/json",
      "X-GitHub-Api-Version": "2022-11-28",
    },
    body: JSON.stringify({ ref }),
  });

  if (!res.ok) {
    const text = await res.text().catch(() => "");
    await auditDispatch(auth.callerClient, workflowId, "failure");
    return Response.json({ error: `GitHub API returned ${res.status}: ${text || res.statusText}` }, { status: 502 });
  }

  const audited = await auditDispatch(auth.callerClient, workflowId, "success");
  return Response.json({ ok: true, workflowId, ref, audited });
}
