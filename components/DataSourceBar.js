"use client";

import { useEffect } from "react";
import { FlaskConical, ShieldAlert } from "lucide-react";
import { useAuth } from "../lib/auth";
import { DEMO_ENABLED } from "../lib/config";

export function DataSourceBar({
  source,
  setSource,
  currency,
  setCurrency,
  note = "Amounts in PHP · dates in Asia/Manila",
}) {
  const { isDemoAuth } = useAuth();

  useEffect(() => {
    if (isDemoAuth && source !== "demo") setSource("demo");
    else if (!DEMO_ENABLED && source !== "warehouse") setSource("warehouse");
  }, [isDemoAuth, source, setSource]);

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
      {setCurrency ? (
        <div className="olap-seg" role="radiogroup" aria-label="Display currency">
          <button
            type="button"
            role="radio"
            aria-checked={currency === "PHP"}
            className={currency === "PHP" ? "on" : ""}
            onClick={() => setCurrency("PHP")}
          >
            PHP
          </button>
          <button
            type="button"
            role="radio"
            aria-checked={currency === "USD"}
            className={currency === "USD" ? "on" : ""}
            onClick={() => setCurrency("USD")}
          >
            USD
          </button>
        </div>
      ) : null}
      <span className="muted small">
        {note}
        {currency === "USD" ? " · USD at 58.50 PHP per USD" : ""}
      </span>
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
  if (source !== "warehouse" || aal === "aal2") return null;
  return (
    <div className="olap-warn card" role="status">
      <div className="olap-row">
        <ShieldAlert size={18} aria-hidden="true" />
        <span>
          <strong>MFA session required for live changes.</strong> Your current session is{" "}
          <code>{aal || "aal1"}</code>; live Super Admin write actions require <code>aal2</code> (TOTP MFA) while{" "}
          <code>require_admin_mfa</code> is enabled.
        </span>
      </div>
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
  const text = label || String(value || "–").replace(/_/g, " ");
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
