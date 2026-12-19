"use client";

import { useEffect, useState } from "react";
import { FlaskConical, ShieldAlert } from "lucide-react";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";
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

export function MfaNotice({ aal, source }) {
  const [open, setOpen] = useState(false);
  if (source !== "warehouse" || aal === "aal2") return null;
  return (
    <div className="olap-warn card" role="status">
      <div className="olap-row" style={{ justifyContent: "space-between", flexWrap: "wrap", gap: "8px" }}>
        <div className="olap-row">
          <ShieldAlert size={18} aria-hidden="true" />
          <span>
            <strong>MFA session required for live changes.</strong> Your current session is{" "}
            <code>{aal || "aal1"}</code>; live Super Admin write actions require <code>aal2</code> (TOTP MFA) while{" "}
            <code>require_admin_mfa</code> is enabled.
          </span>
        </div>
        <button type="button" className="olap-small-btn" onClick={() => setOpen((v) => !v)}>
          {open ? "Hide MFA" : "Verify / Set up MFA"}
        </button>
      </div>
      {open ? <MfaPanel onVerified={() => setOpen(false)} /> : null}
    </div>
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
