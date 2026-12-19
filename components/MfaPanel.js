"use client";

import { useCallback, useEffect, useState } from "react";
import { KeyRound, QrCode, ShieldCheck } from "lucide-react";
import { useAuth } from "../lib/auth";
import { getSupabase } from "../lib/supabase";

/**
 * Inline TOTP MFA enrollment and verification panel.
 * Upgrades an aal1 Supabase session to aal2 so Super Admin write RPCs succeed.
 */
export default function MfaPanel({ onVerified }) {
  const { refreshProfile } = useAuth();
  const [status, setStatus] = useState("loading"); // loading | verify | enroll_idle | enroll_qr
  const [factorId, setFactorId] = useState("");
  const [qrCode, setQrCode] = useState("");
  const [secret, setSecret] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const loadFactors = useCallback(async () => {
    setStatus("loading");
    setError("");
    try {
      const supabase = getSupabase();
      const { data, error: listErr } = await supabase.auth.mfa.listFactors();
      if (listErr) throw listErr;
      const verified = data?.totp?.find((f) => f.status === "verified");
      if (verified) {
        setFactorId(verified.id);
        setStatus("verify");
      } else {
        setFactorId("");
        setStatus("enroll_idle");
      }
    } catch (err) {
      setError(err?.message || "Could not load MFA factors.");
      setStatus("enroll_idle");
    }
  }, []);

  useEffect(() => {
    loadFactors();
  }, [loadFactors]);

  async function startEnroll() {
    setBusy(true);
    setError("");
    try {
      const supabase = getSupabase();
      // Supabase listFactors() puts only verified factors in `totp`; `all` includes unverified ones.
      const { data: existing } = await supabase.auth.mfa.listFactors();
      for (const f of existing?.all || existing?.totp || []) {
        if (f.status !== "verified") {
          await supabase.auth.mfa.unenroll({ factorId: f.id });
        }
      }

      const { data, error: enrollErr } = await supabase.auth.mfa.enroll({
        factorType: "totp",
        friendlyName: "OmniSpace Admin",
      });
      if (enrollErr) throw enrollErr;
      setFactorId(data.id);
      setQrCode(data.totp.qr_code);
      setSecret(data.totp.secret);
      setCode("");
      setStatus("enroll_qr");
    } catch (err) {
      setError(err?.message || "Could not start TOTP enrollment.");
    } finally {
      setBusy(false);
    }
  }

  async function verifyCode(e) {
    e.preventDefault();
    const cleaned = code.replace(/\s+/g, "");
    if (!/^\d{6}$/.test(cleaned)) {
      setError("Enter the 6-digit code from your authenticator app.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      const supabase = getSupabase();
      const { data: ch, error: chErr } = await supabase.auth.mfa.challenge({ factorId });
      if (chErr) throw chErr;
      const { error: verErr } = await supabase.auth.mfa.verify({
        factorId,
        challengeId: ch.id,
        code: cleaned,
      });
      if (verErr) throw verErr;
      await supabase.auth.refreshSession();
      refreshProfile?.();
      setCode("");
      onVerified?.();
    } catch (err) {
      setError(err?.message || "Invalid or expired code. Please try again.");
    } finally {
      setBusy(false);
    }
  }

  if (status === "loading") {
    return <p className="muted small mt-3">Checking MFA enrollment…</p>;
  }

  if (status === "enroll_idle") {
    return (
      <div className="mt-3">
        <p className="small">
          No verified authenticator app is enrolled on your account yet. Set up TOTP MFA once to unlock Super Admin
          actions.
        </p>
        {error ? <div className="form-error mt-2">{error}</div> : null}
        <div className="olap-row mt-2">
          <button type="button" className="olap-small-btn" disabled={busy} onClick={startEnroll}>
            <QrCode size={14} aria-hidden="true" /> {busy ? "Preparing QR…" : "Set up TOTP Authenticator"}
          </button>
        </div>
      </div>
    );
  }

  return (
    <form onSubmit={verifyCode} className="mt-3">
      {status === "enroll_qr" ? (
        <div className="olap-row" style={{ alignItems: "flex-start", gap: "16px", flexWrap: "wrap", marginBottom: "10px" }}>
          {qrCode ? (
            <img
              src={qrCode}
              alt="Scan this QR code with your authenticator app"
              width={148}
              height={148}
              style={{ background: "#fff", padding: "6px", borderRadius: "8px", border: "1px solid var(--border, #d8dee9)" }}
            />
          ) : null}
          <div style={{ maxWidth: "360px" }}>
            <p className="small" style={{ marginTop: 0 }}>
              Scan this QR code in Google Authenticator, 1Password, or Authy, then enter the 6-digit code below.
            </p>
            {secret ? (
              <p className="muted small" style={{ wordBreak: "break-all" }}>
                Manual key: <code>{secret}</code>
              </p>
            ) : null}
          </div>
        </div>
      ) : (
        <p className="small">
          Enter the 6-digit code from your authenticator app to upgrade this session to <code>aal2</code>.
        </p>
      )}

      <div className="olap-row mt-2" style={{ gap: "8px", alignItems: "center", flexWrap: "wrap" }}>
        <input
          type="text"
          inputMode="numeric"
          autoComplete="one-time-code"
          maxLength={6}
          placeholder="123456"
          aria-label="6-digit authenticator code"
          value={code}
          onChange={(e) => setCode(e.target.value)}
          style={{ width: "130px" }}
          required
        />
        <button type="submit" className="olap-small-btn" disabled={busy}>
          {status === "enroll_qr" ? (
            <ShieldCheck size={14} aria-hidden="true" />
          ) : (
            <KeyRound size={14} aria-hidden="true" />
          )}{" "}
          {busy ? "Verifying…" : status === "enroll_qr" ? "Confirm & Verify" : "Verify MFA (aal2)"}
        </button>
      </div>
      {error ? <div className="form-error mt-2">{error}</div> : null}
    </form>
  );
}
