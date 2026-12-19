"use client";

import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { useAuth } from "../lib/auth";
import { getSupabase } from "../lib/supabase";
import { APP_NAME, DEMO_ENABLED, homeFor } from "../lib/config";

export default function LoginForm() {
  const { session, loading, role, signInDemo } = useAuth();
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!loading && session) router.replace(homeFor(role));
  }, [loading, session, role, router]);

  async function onSubmit(e) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const { error } = await getSupabase().auth.signInWithPassword({ email, password });
      if (error) setError(error.message);
    } catch (err) {
      setError(err?.message || "Supabase is not configured in .env.local.");
    }
    setBusy(false);
  }

  return (
    <main className="login">
      <form className="card" onSubmit={onSubmit}>
        <h1>{APP_NAME}</h1>
        <p className="muted">Sign in with your organization account.</p>
        <label>
          Email
          <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="username" required />
        </label>
        <label>
          Password
          <input
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            autoComplete="current-password"
            required
          />
        </label>
        {error ? <p className="error">{error}</p> : null}
        <button type="submit" disabled={busy}>
          {busy ? "Signing in…" : "Sign in"}
        </button>

        {DEMO_ENABLED ? (
        <div className="login-demo">
          <p className="muted small">
            <strong>Local Demo Preview</strong> (browser-only; does not connect to Supabase):
          </p>
          <div className="olap-row">
            <button
              type="button"
              className="ghost olap-small-btn"
              onClick={() => signInDemo("super_admin")}
            >
              Demo Super Admin
            </button>
            <button
              type="button"
              className="ghost olap-small-btn"
              onClick={() => signInDemo("executive")}
            >
              Demo Executive
            </button>
          </div>
        </div>
        ) : null}
      </form>
    </main>
  );
}
