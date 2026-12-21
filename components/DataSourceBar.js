"use client";

import { useEffect, useState } from "react";
import { FlaskConical } from "lucide-react";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";
import { getSupabase } from "../lib/supabase";
import MfaPanel from "./MfaPanel";

// Data source switch (local demo builds only) and an optional note. Amounts are always shown in PHP: the earlier
// USD option used a fixed 58.50 rate, which would have shown wrong figures, so it was removed.
export function DataSourceBar({ source, setSource, note = "Amounts in PHP · dates in Asia/Manila" }) {
  const { isDemoAuth } = useAuth();

  useEffect(() => {
    if (isDemoAuth && source !== "demo") setSource("demo");
    else if (!DEMO_ENABLED && source !== "warehouse") setSource("warehouse");
  }, [isDemoAuth, source, setSource]);

  if (!DEMO_ENABLED && !note) return null;
  return (
    <div className="olap-source">
      {DEMO_ENABLED ? (
      <div className="olap-seg" role="radiogroup" aria-label="Data source">
        <button
          type="button"
          role="radio"
          aria-checked={source === "warehouse"}
          className={source === "warehouse" ? "on" : ""}
          disabled={isDemoAuth}
          title={isDemoAuth ? "Sign in with a real Supabase account to query the live warehouse" : undefined}
          onClick={() => setSource("warehouse")}
        >
          Warehouse
        </button>
        <button
          type="button"
          role="radio"
          aria-checked={source === "demo"}
          className={source === "demo" ? "on" : ""}
          onClick={() => setSource("demo")}
        >
          Demo data
        </button>
      </div>
      ) : null}
      {note ? <span className="muted small">{note}</span> : null}
    </div>
  );
}

export function DemoBanner({ actionNote = "nothing is saved to Supabase" }) {
  if (!DEMO_ENABLED) return null;
  return (
    <div className="olap-demo" role="note">
      <FlaskConical size={18} aria-hidden="true" />
      <span>
        <strong>Demo data.</strong> These are made-up records for preview and review in your browser; {actionNote}.
      </span>
    </div>
  );
}

// Two-step verification prompt for Super Admins (system review G-01, database update 58). It shows only to a Super
// Admin who has enrolled an authenticator app but whose current session was opened with the password alone (aal1),
// so their admin changes keep working once two-step verification is switched on in Settings. Executives, demo
// sessions and Super Admins without an enrolled app see nothing here; Settings → Two-step verification is where an
// app is enrolled.
export function MfaNotice({ aal, source = "warehouse" }) {
  const { role, isDemoAuth } = useAuth();
  const [hasFactor, setHasFactor] = useState(false);
  const eligible = role === "super_admin" && !isDemoAuth && source !== "demo" && aal !== "aal2";

  useEffect(() => {
    let cancelled = false;
    if (!eligible) {
      setHasFactor(false);
      return undefined;
    }
    getSupabase()
      .auth.mfa.listFactors()
      .then(({ data }) => {
        if (!cancelled) setHasFactor(Boolean(data?.totp?.some((f) => f.status === "verified")));
      })
      .catch(() => {
        if (!cancelled) setHasFactor(false);
      });
    return () => {
      cancelled = true;
    };
  }, [eligible]);

  if (!eligible || !hasFactor) return null;
  return (
    <section className="card" role="note" aria-label="Two-step verification">
      <strong>Verify this session</strong>
      <p className="muted small">
        You signed in with your password only. Enter the code from your authenticator app so your Super Admin changes
        are accepted when two-step verification is required.
      </p>
      <MfaPanel />
    </section>
  );
}

const GOOD_STATES = new Set(["ok", "approved", "active", "matched", "succeeded", "resolved", "success", "In stock", "loaded"]);
const WARN_STATES = new Set([
  "provisional",
  "pending",
  "partial",
  "replay_requested",
  "never_synced",
  "paused",
  "Low stock",
  "warning",
  "unchanged",
  "queued",
  "running",
]);
const BAD_STATES = new Set([
  "failed",
  "error",
  "mismatch",
  "open",
  "Out of stock",
  "discarded",
  "inactive",
  "rejected",
  "cancelled",
  "deleted",
]);

export function StatusBadge({ value, label }) {
  const raw = label || String(value || "–").replace(/_/g, " ");
  const text = raw.charAt(0).toUpperCase() + raw.slice(1);
  let tone = "";
  if (GOOD_STATES.has(value)) tone = "good";
  else if (WARN_STATES.has(value)) tone = "warn";
  else if (BAD_STATES.has(value)) tone = "bad";
  return <span className={`pill ${tone}`}>{text}</span>;
}

export function MissingSourceNotice({ message, onUseDemo }) {
  return (
    <section className="card notice" role="status">
      <div>
        <h2>This data could not be loaded</h2>
        <p className="muted">{message}</p>
        {onUseDemo && DEMO_ENABLED ? (
          <button type="button" onClick={onUseDemo}>
            Switch to Demo data
          </button>
        ) : null}
      </div>
    </section>
  );
}
