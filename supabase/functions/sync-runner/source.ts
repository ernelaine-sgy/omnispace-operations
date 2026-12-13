// HTTP client for one organization's OmniSpace sync gateway (contract v1.3 over the Supabase Data API).
// Plain TypeScript: no Deno- or Node-specific APIs, so the same file runs in the Edge Function (Deno) and in the local
// tests (Node 22). Never logs or returns the password or the access token.

export type FetchLike = (url: string, init: RequestInit) => Promise<Response>;

export interface SourceOptions {
  fetchImpl: FetchLike;
  maxRetries: number;      // extra attempts for transient failures (network, 429, 5xx)
  retryBaseMs: number;     // backoff: base * 2^attempt
  requestTimeoutMs: number;
  sleep: (ms: number) => Promise<void>;
}

/** A failure with a short code that goes into sync_batch.failure_code / org_connection.last_error_code. */
export class SyncError extends Error {
  code: string;
  constructor(code: string, message: string) { super(message); this.code = code; this.name = "SyncError"; }
}

const TRANSIENT = new Set([429, 500, 502, 503, 504]);

export class SourceClient {
  private token: string | null = null;
  private endpoint: string; private publishableKey: string; private o: SourceOptions;

  constructor(endpoint: string, publishableKey: string, o: SourceOptions) {
    this.endpoint = endpoint; this.publishableKey = publishableKey; this.o = o;
    if (!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(endpoint)) throw new SyncError("CONFIG_ERROR", "endpoint is not a Supabase project URL");
    if (publishableKey.startsWith("sb_secret_")) throw new SyncError("CONFIG_ERROR", "a secret key was configured; refusing to use it");
  }

  /** One request with retries for transient failures. Returns status and parsed JSON (or null). */
  private async request(path: string, init: { method: string; headers?: Record<string, string>; body?: unknown }):
      Promise<{ status: number; json: any }> {
    let lastErr = "";
    for (let attempt = 0; attempt <= this.o.maxRetries; attempt++) {
      if (attempt > 0) await this.o.sleep(this.o.retryBaseMs * 2 ** (attempt - 1));
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), this.o.requestTimeoutMs);
      try {
        const headers: Record<string, string> = { apikey: this.publishableKey, "Content-Type": "application/json", ...(init.headers ?? {}) };
        if (this.token) headers["Authorization"] = `Bearer ${this.token}`;
        const res = await this.o.fetchImpl(this.endpoint + path, {
          method: init.method, headers, signal: ctrl.signal,
          body: init.body === undefined ? undefined : JSON.stringify(init.body),
        });
        const text = await res.text();
        let json: any = null;
        try { json = text ? JSON.parse(text) : null; } catch { json = null; }
        if (TRANSIENT.has(res.status) && attempt < this.o.maxRetries) { lastErr = `HTTP ${res.status}`; continue; }
        return { status: res.status, json };
      } catch (e) {
        lastErr = e instanceof Error ? e.name : "error";
        if (attempt >= this.o.maxRetries) throw new SyncError("SOURCE_UNREACHABLE", `no answer from the source (${lastErr})`);
      } finally {
        clearTimeout(timer);
      }
    }
    throw new SyncError("SOURCE_UNREACHABLE", `no answer from the source (${lastErr})`);
  }

  async signIn(email: string, password: string): Promise<void> {
    this.token = null;
    const r = await this.request("/auth/v1/token?grant_type=password", { method: "POST", body: { email, password } });
    if (r.status === 200 && typeof r.json?.access_token === "string") { this.token = r.json.access_token; return; }
    if (r.status === 400 || r.status === 401 || r.status === 422) throw new SyncError("AUTH_FAILED", "the sync account could not sign in");
    throw new SyncError("SOURCE_ERROR", `sign-in answered HTTP ${r.status}`);
  }

  async signOut(): Promise<void> {
    if (!this.token) return;
    try { await this.request("/auth/v1/logout?scope=local", { method: "POST" }); } catch { /* best effort */ }
    this.token = null;
  }

  private async rpc(fn: string, args: Record<string, unknown>): Promise<any> {
    const r = await this.request(`/rest/v1/rpc/${fn}`, { method: "POST", headers: { "Content-Profile": "omnispace_sync" }, body: args });
    if (r.status === 200) return r.json;
    const code = typeof r.json?.code === "string" ? r.json.code : "";
    if (r.status === 401 || r.status === 403) throw new SyncError("GATEWAY_DENIED", `the gateway refused the sync account (HTTP ${r.status} ${code})`);
    if (r.status === 404 || r.status === 406) throw new SyncError("GATEWAY_MISSING", `omnispace_sync is not installed or not exposed (HTTP ${r.status} ${code})`);
    if (r.status === 400) throw new SyncError("SOURCE_REJECTED_REQUEST", `the adapter rejected the request (${String(r.json?.message ?? code).slice(0, 80)})`);
    throw new SyncError("SOURCE_ERROR", `the source answered HTTP ${r.status}`);
  }

  meta(): Promise<any> { return this.rpc("meta", {}); }

  getPage(entity: string, updatedSince: string, afterKey: string | null, updatedUntil: string, limit: number): Promise<any> {
    return this.rpc("get_page", { entity, updated_since: updatedSince, after_key: afterKey, updated_until: updatedUntil, limit });
  }
}
