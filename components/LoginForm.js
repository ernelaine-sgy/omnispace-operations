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
  const [show, setShow] = useState(false);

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

  // Laid out like the portal design's sign-in: brand panel on the left, the form on the right (form only on phones).
  return (
    <div className="login-page">
      <div className="login-brand">
        <div className="brand" aria-hidden="true">
          <img className="brand-light" src="/omnispace-official-light.svg" alt="" />
          <img className="brand-dark" src="/omnispace-official.svg" alt="" />
        </div>
        <div className="login-copy">
          <span className="badge badge-info">
            <span className="badge-dot" />
            Centralized operations
          </span>
          <h1>One view across every store.</h1>
          <p>Sales, data health and reports from every connected store, in one place.</p>
        </div>
      </div>
      <main className="login-panel">
        <div className="login-card">
          <div className="mobile-login-logo brand" aria-hidden="true">
            <img className="brand-light" src="/omnispace-official-light.svg" alt="" />
          <img className="brand-dark" src="/omnispace-official.svg" alt="" />
          </div>
          <p className="eyebrow">Welcome back</p>
          <h2>Sign in to {APP_NAME}</h2>
          <p>Use your organization account.</p>
          <form onSubmit={onSubmit}>
            <label className="field">
              <span>Email address</span>
              <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="username" required />
            </label>
            <label className="field">
              <span>Password</span>
              <span className="password-input">
                <input
                  type={show ? "text" : "password"}
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  autoComplete="current-password"
                  required
                />
                <button type="button" onClick={() => setShow(!show)} aria-label={show ? "Hide password" : "Show password"}>
                  {show ? "Hide" : "Show"}
                </button>
              </span>
            </label>
            {error ? <div className="form-error">{error}</div> : null}
            <button type="submit" className="btn btn-primary full" disabled={busy}>
              {busy ? "Signing in…" : "Sign in"}
            </button>
          </form>

          {DEMO_ENABLED ? (
            <div className="login-demo">
              <strong>Local demo preview</strong>
              <span className="muted small">Browser only; does not connect to Supabase.</span>
              <div className="olap-row">
                <button type="button" className="btn btn-secondary" onClick={() => signInDemo("super_admin")}>
                  Demo Super Admin
                </button>
                <button type="button" className="btn btn-secondary" onClick={() => signInDemo("executive")}>
                  Demo Executive
                </button>
              </div>
            </div>
          ) : null}
        </div>
      </main>
    </div>
  );
}
