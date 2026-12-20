"use client";

import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { ArrowRight, ChartLine, Database, ListChecks, Lock, Mail } from "lucide-react";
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
          <h1>
            Three organizations. <span className="login-gradient">One clear view.</span>
          </h1>
          <p>OmniSpace brings each organization&apos;s data into one warehouse, so the owner can see sales, margin and data health in one place.</p>
          <ul className="login-features">
            <li>
              <span className="login-feature-icon" aria-hidden="true"><ChartLine size={16} /></span>
              Sales and margin, consolidated across all three
            </li>
            <li>
              <span className="login-feature-icon" aria-hidden="true"><Database size={16} /></span>
              Data quality checked on every warehouse sync
            </li>
            <li>
              <span className="login-feature-icon" aria-hidden="true"><ListChecks size={16} /></span>
              Insights and OLAP analysis to guide decisions
            </li>
          </ul>
        </div>
      </div>
      <main className="login-panel">
        <div className="login-stage">
          <span className="login-drop login-drop-1" aria-hidden="true" />
          <span className="login-drop login-drop-2" aria-hidden="true" />
          <span className="login-drop login-drop-3" aria-hidden="true" />
          <span className="login-drop login-drop-4" aria-hidden="true" />
          <span className="login-drop login-drop-5" aria-hidden="true" />
          <div className="login-card">
            <div className="mobile-login-logo brand" aria-hidden="true">
              <img className="brand-light" src="/omnispace-official-light.svg" alt="" />
            <img className="brand-dark" src="/omnispace-official.svg" alt="" />
            </div>
            <p className="eyebrow">Welcome back</p>
            <h2>Sign in to {APP_NAME}</h2>
            <p>For Super Admins and Executives.</p>
            <form onSubmit={onSubmit}>
              <label className="field">
                <span>Email address</span>
                <span className="login-input">
                  <span className="login-input-icon" aria-hidden="true"><Mail size={16} /></span>
                  <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="username" required />
                </span>
              </label>
              <label className="field">
                <span>Password</span>
                <span className="password-input">
                  <span className="login-input-icon" aria-hidden="true"><Lock size={16} /></span>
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
                {busy ? null : <ArrowRight size={16} aria-hidden="true" />}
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
        </div>
      </main>
    </div>
  );
}
