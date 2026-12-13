"use client";

import { useCallback, useEffect, useState } from "react";
import { AlertTriangle, CheckCircle2, KeyRound, Pause, Play, RefreshCw, Settings2, ShieldCheck, X } from "lucide-react";
import { getSupabase } from "../lib/supabase";
import { ORGS } from "../lib/config";
import { dateTime, int, relative } from "../lib/format";
import { ERROR_HELP, actionError, loadIntegration, meaningfulBatches, needsMfa, quarantineReasons, validateConnectionForm } from "../lib/integration";
import { explainError } from "../lib/reporting";
import { enrollTotp, mfaState, verifyTotp } from "../lib/mfa";
import PageHeader from "./PageHeader";

const STATUS = {
  ok: ["good", "Up to date"], stale: ["warn", "Stale"], failed: ["bad", "Failing"], paused: ["muted", "Paused"],
  never_synced: ["warn", "Never synced"], not_configured: ["muted", "Not configured"],
};

function Badge({ status }) {
  const [tone, label] = STATUS[status] || ["muted", status];
  return <span className={`badge ${tone}`} data-testid="status-badge">{label}</span>;
}

// ---------------------------------------------------------------- MFA step-up dialog
function MfaDialog({ onDone, onCancel }) {
  const [phase, setPhase] = useState("checking"); // checking | enroll | verify
  const [factorId, setFactorId] = useState(null);
  const [qr, setQr] = useState(null);
  const [secret, setSecret] = useState(null);
  const [code, setCode] = useState("");
  const [err, setErr] = useState(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    mfaState().then((s) => {
      if (s.level === "aal2") return onDone();
      if (s.factor) { setFactorId(s.factor.id); setPhase("verify"); }
      else enrollTotp().then((e) => { setFactorId(e.factorId); setQr(e.qrCode); setSecret(e.secret); setPhase("enroll"); })
        .catch((e) => setErr(e.message));
    }).catch((e) => setErr(e.message));
  }, [onDone]);

  const submit = async (ev) => {
    ev.preventDefault();
    setBusy(true); setErr(null);
    try { await verifyTotp(factorId, code); onDone(); }
    catch (e) { setErr(e.message?.includes("Invalid") || e.status === 422 ? "That code is not valid. Use the current 6-digit code." : e.message); }
    finally { setBusy(false); }
  };

  return (
    <div className="dialog-backdrop" role="presentation">
      <form className="dialog card" role="dialog" aria-modal="true" aria-labelledby="mfa-title" onSubmit={submit} data-testid="mfa-dialog">
        <div className="dialog-head"><h2 id="mfa-title"><ShieldCheck size={18} aria-hidden="true" /> Verify it's you</h2>
          <button type="button" className="icon-btn" onClick={onCancel} aria-label="Cancel"><X size={18} /></button></div>
        <p className="muted small">Changing a connection or starting a sync needs multi-factor authentication.</p>
        {phase === "checking" && !err ? <p className="muted">Checking…</p> : null}
        {phase === "enroll" ? (
          <>
            <p>Scan this QR code with an authenticator app (Google Authenticator, Microsoft Authenticator, 1Password…), then enter the code it shows.</p>
            {qr ? <img src={qr} alt="QR code for your authenticator app" width={180} height={180} className="qr" /> : null}
            <p className="muted small">Can't scan? Enter this key manually: <code data-testid="totp-secret">{secret}</code></p>
          </>
        ) : null}
        {phase === "verify" ? <p>Enter the 6-digit code from your authenticator app.</p> : null}
        {phase !== "checking" ? (
          <label className="field">Code
            <input inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" maxLength={6} value={code}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, ""))} data-testid="mfa-code" autoFocus />
          </label>
        ) : null}
        {err ? <p className="error small" role="alert">{err}</p> : null}
        <div className="dialog-actions">
          <button type="button" className="btn ghost" onClick={onCancel}>Cancel</button>
          <button type="submit" className="btn" disabled={busy || code.length !== 6} data-testid="mfa-submit">Verify</button>
        </div>
      </form>
    </div>
  );
}

// ---------------------------------------------------------------- configure dialog
function ConfigureDialog({ conn, onSubmit, onCancel }) {
  const [f, setF] = useState({ endpoint: conn.endpoint || "", publishableKey: "", syncEmail: conn.sync_email || "", password: "" });
  const [errors, setErrors] = useState({});
  const [serverErr, setServerErr] = useState(null);
  const [busy, setBusy] = useState(false);
  const set = (k) => (e) => setF({ ...f, [k]: e.target.value.trim() });
  const submit = async (ev) => {
    ev.preventDefault();
    const v = validateConnectionForm(f);
    setErrors(v); setServerErr(null);
    if (Object.keys(v).length) return;
    setBusy(true);
    const err = await onSubmit(f);
    setBusy(false);
    if (err) setServerErr(err);
  };
  const field = (k, label, props = {}) => (
    <label className="field">{label}
      <input value={f[k]} onChange={set(k)} aria-invalid={Boolean(errors[k])} data-testid={`cfg-${k}`} {...props} />
      {errors[k] ? <span className="error small">{errors[k]}</span> : null}
    </label>
  );
  return (
    <div className="dialog-backdrop" role="presentation">
      <form className="dialog card" role="dialog" aria-modal="true" aria-labelledby="cfg-title" onSubmit={submit} data-testid="configure-dialog">
        <div className="dialog-head"><h2 id="cfg-title"><Settings2 size={18} aria-hidden="true" /> Configure {ORGS[conn.org_code]?.name || conn.org_code}</h2>
          <button type="button" className="icon-btn" onClick={onCancel} aria-label="Cancel"><X size={18} /></button></div>
        <p className="muted small">From the store's developer: project URL, publishable key, and the sync account created by the gateway script. Never use or accept a secret key.</p>
        {field("endpoint", "Project URL", { placeholder: "https://abcdefghijklmnopqrst.supabase.co" })}
        {field("publishableKey", "Publishable key", { placeholder: conn.publishable_key_masked || "sb_publishable_…", autoComplete: "off" })}
        {field("syncEmail", "Sync account e-mail", { type: "email" })}
        {field("password", conn.password_stored ? "Sync account password (re-enter to change)" : "Sync account password", { type: "password", autoComplete: "new-password" })}
        <p className="muted small">The password is stored in Supabase Vault and cannot be shown again.</p>
        {serverErr ? <p className="error small" role="alert" data-testid="cfg-server-error">{serverErr}</p> : null}
        <div className="dialog-actions">
          <button type="button" className="btn ghost" onClick={onCancel}>Cancel</button>
          <button type="submit" className="btn" disabled={busy} data-testid="cfg-save">Save</button>
        </div>
      </form>
    </div>
  );
}

// ---------------------------------------------------------------- one connection
function ConnectionCard({ c, onAction, busy }) {
  const meta = ORGS[c.org_code] || { name: c.org_name };
  const pending = c.registry_status === "pending";
  const rec = c.reconciliation || {};
  return (
    <article className="card conn" data-testid={`conn-${c.org_code}`}>
      <header className="conn-head">
        <div><h2>{meta.name}</h2><span className="muted small">{c.org_code}{c.registry_status !== "approved" ? ` · ${c.registry_status}` : ""}</span></div>
        <Badge status={pending ? "not_configured" : c.status} />
      </header>
      {pending ? (
        <p className="muted">Not connected. ZPU Computers PH has no adapter yet: its source questions must be answered first (decision D9). No data is pulled.</p>
      ) : (
        <>
          <dl className="facts">
            <div><dt>Last successful sync</dt><dd data-testid="last-success">{c.last_success_at ? <>{relative(c.last_success_at)}<span className="muted small"> · {dateTime(c.last_success_at)}</span></> : "Never"}</dd></div>
            <div><dt>Next scheduled sync</dt><dd data-testid="next-sync">{c.next_sync_at ? <>{relative(c.next_sync_at)}<span className="muted small"> · {dateTime(c.next_sync_at)}</span></> : c.is_enabled ? "–" : "Disabled"}</dd></div>
            <div><dt>Schedule</dt><dd>Every {c.schedule_minutes} min{c.sync_requested_at ? <span className="badge warn small-badge" data-testid="sync-requested">Sync now requested</span> : null}{c.running ? <span className="badge good small-badge">Running</span> : null}</dd></div>
            <div><dt>Connection</dt><dd className="small">{c.transport === "data_api" ? <>{c.endpoint}<br /><span className="muted">{c.publishable_key_masked} · {c.sync_email} · password {c.password_stored ? "stored in Vault" : "missing"}</span></> : <span className="muted">Not configured</span>}</dd></div>
            <div><dt>Reconciliation</dt><dd>{rec.days ? <>{int(rec.match)} of {int(rec.days)} days match{rec.mismatch ? <span className="muted small"> · {int(rec.mismatch)} differ</span> : null}</> : <span className="muted">No synced days yet</span>}</dd></div>
            <div><dt>Open quarantine</dt><dd>{int(c.open_quarantine)} rows{c.failed_batches_24h ? <span className="error small"> · {c.failed_batches_24h} failed batches (24 h)</span> : null}</dd></div>
          </dl>
          {c.last_error_code && c.status === "failed" ? (
            <div className="conn-error" role="alert" data-testid="last-error"><AlertTriangle size={18} aria-hidden="true" />
              <div><strong>{c.last_error_code}</strong><p className="small">{ERROR_HELP[c.last_error_code] || "See the sync log below."}</p></div></div>
          ) : null}
          <div className="conn-actions">
            <button type="button" className="btn" disabled={busy || !c.is_enabled} onClick={() => onAction("sync", c)} data-testid="sync-now"><RefreshCw size={16} aria-hidden="true" /> Sync now</button>
            {c.is_enabled ? (
              <button type="button" className="btn ghost" disabled={busy} onClick={() => onAction("disable", c)} data-testid="disable"><Pause size={16} aria-hidden="true" /> Disable</button>
            ) : (
              <button type="button" className="btn ghost" disabled={busy || c.transport !== "data_api"} onClick={() => onAction("enable", c)} data-testid="enable"><Play size={16} aria-hidden="true" /> Enable</button>
            )}
            <button type="button" className="btn ghost" disabled={busy} onClick={() => onAction("configure", c)} data-testid="configure"><KeyRound size={16} aria-hidden="true" /> Configure</button>
          </div>
        </>
      )}
    </article>
  );
}

// ---------------------------------------------------------------- page
export default function DataIntegrationView() {
  const [state, setState] = useState({ loading: true, error: null, data: null });
  const [flash, setFlash] = useState(null);
  const [busy, setBusy] = useState(false);
  const [mfaFor, setMfaFor] = useState(null);       // a function to run after MFA succeeds
  const [configuring, setConfiguring] = useState(null);

  const reload = useCallback(() => {
    loadIntegration(getSupabase())
      .then((data) => setState({ loading: false, error: null, data }))
      .catch((e) => setState({ loading: false, error: explainError(e), data: null }));
  }, []);
  useEffect(() => { reload(); }, [reload]);

  // Run an admin RPC; if the database says MFA is required, step up and retry once.
  const runAdmin = useCallback(async (fn, okText) => {
    setBusy(true); setFlash(null);
    const attempt = async () => {
      const { error } = await fn();
      if (!error) { setFlash({ tone: "good", text: okText }); reload(); return null; }
      if (needsMfa(error)) return "MFA";
      return actionError(error);
    };
    const r = await attempt();
    setBusy(false);
    if (r === "MFA") {
      return new Promise((resolve) => setMfaFor(() => async () => { setMfaFor(null); setBusy(true); const r2 = await attempt(); setBusy(false); if (r2 && r2 !== "MFA") setFlash({ tone: "bad", text: r2 }); resolve(r2 === "MFA" ? "MFA verification did not take effect." : r2); }));
    }
    if (r) setFlash({ tone: "bad", text: r });
    return r;
  }, [reload]);

  const api = () => getSupabase().schema("api");
  const onAction = (kind, c) => {
    const name = ORGS[c.org_code]?.name || c.org_code;
    if (kind === "sync") runAdmin(() => api().rpc("admin_request_sync", { p_org_code: c.org_code }), `Sync requested for ${name}. It starts at the next 5-minute tick.`);
    if (kind === "enable") runAdmin(() => api().rpc("admin_set_connection_enabled", { p_org_code: c.org_code, p_enabled: true }), `${name} enabled.`);
    if (kind === "disable") runAdmin(() => api().rpc("admin_set_connection_enabled", { p_org_code: c.org_code, p_enabled: false }), `${name} disabled. No data is pulled until it is enabled again.`);
    if (kind === "configure") setConfiguring(c);
  };
  const saveConfig = async (c, f) => {
    const err = await runAdmin(() => api().rpc("admin_configure_connection", {
      p_org_code: c.org_code, p_endpoint: f.endpoint, p_publishable_key: f.publishableKey, p_sync_email: f.syncEmail, p_sync_password: f.password,
    }), `${ORGS[c.org_code]?.name || c.org_code} configured. The password is stored in Vault.`);
    if (!err) setConfiguring(null);
    return err;
  };

  const d = state.data;
  const reasons = d ? quarantineReasons(d.quarantine) : [];
  const bt = d ? meaningfulBatches(d.batches) : null;
  return (
    <>
      <PageHeader title="Data Integration" subtitle="Store connections, synchronization and data quality (Super Admin)" />
      <p className="muted small">Each store is read through its own read-only gateway; OmniSpace never writes to a store's database. The sync runner starts every 5 minutes and pulls each store when its schedule is due.</p>
      {flash ? <div className={`flash ${flash.tone}`} role="status" data-testid="flash">{flash.tone === "good" ? <CheckCircle2 size={16} aria-hidden="true" /> : <AlertTriangle size={16} aria-hidden="true" />} {flash.text}</div> : null}
      {state.error ? (
        <section className="card notice" role="alert" data-testid="di-error"><AlertTriangle size={20} aria-hidden="true" /><div><h2>Data Integration unavailable</h2><p className="muted">{state.error}</p></div></section>
      ) : state.loading ? <p className="muted">Loading…</p> : (
        <>
          <section className="conns">{d.connections.map((c) => <ConnectionCard key={c.org_code} c={c} onAction={onAction} busy={busy} />)}</section>

          <section className="card">
            <h2>Sync runs</h2>
            {d.runs.length === 0 ? <p className="muted">No runs yet.</p> : (
              <div className="scroll"><table className="data" data-testid="runs">
                <thead><tr><th>When</th><th>Store</th><th>Result</th><th>Details</th></tr></thead>
                <tbody>{d.runs.map((r) => (
                  <tr key={r.log_id} className={r.level === "error" ? "row-bad" : ""}>
                    <td className="nowrap">{dateTime(r.logged_at)}</td><td>{r.org_code}</td>
                    <td><span className={`badge ${r.level === "error" ? "bad" : r.level === "warning" ? "warn" : "good"}`}>{r.event === "sync.run_finished" ? "Finished" : r.event === "sync.run_failed" ? "Failed" : "Batch failed"}</span></td>
                    <td className="small">{r.details?.code ? <><strong>{r.details.code}</strong> · {ERROR_HELP[r.details.code] || r.message}</> :
                      r.event === "sync.run_finished" ? `${int(r.details?.received)} received · ${int(r.details?.loaded)} loaded · ${int(r.details?.rejected)} rejected · ${int(r.details?.pages)} pages${r.message?.includes("partial") ? " · continues next run" : ""}` : r.message}</td>
                  </tr>))}</tbody>
              </table></div>
            )}
          </section>

          <section className="card">
            <h2>Batches</h2>
            <p className="muted small" data-testid="batches-note">Batches that carried rows or did not succeed, newest first.{bt.hiddenEmpty ? ` ${bt.hiddenEmpty} empty backfill windows among the latest ${bt.scanned} batches are not listed.` : ""}</p>
            {bt.shown.length === 0 ? <p className="muted">No batches yet.</p> : (
              <div className="scroll"><table className="data" data-testid="batches">
                <thead><tr><th>Queued</th><th>Store</th><th>Entity</th><th>Type</th><th>Status</th><th className="r">Received</th><th className="r">Accepted</th><th className="r">Rejected</th><th>Failure</th></tr></thead>
                <tbody>{bt.shown.map((b) => (
                  <tr key={b.batch_id}>
                    <td className="nowrap">{dateTime(b.queued_at)}</td><td>{b.org_code}</td><td>{b.entity}</td><td>{b.run_type}</td>
                    <td><span className={`badge ${b.status === "succeeded" ? "good" : b.status === "partial" ? "warn" : b.status === "failed" ? "bad" : "muted"}`}>{b.status}</span></td>
                    <td className="r">{int(b.records_received)}</td><td className="r">{int(b.records_accepted)}</td><td className="r">{int(b.records_rejected)}</td>
                    <td className="small">{b.failure_code || ""}</td>
                  </tr>))}</tbody>
              </table></div>
            )}
          </section>

          <section className="card">
            <h2>Data quality: open quarantine</h2>
            {reasons.length === 0 ? <p className="muted">No rejected rows waiting for review.</p> : (
              <table className="data" data-testid="quarantine"><thead><tr><th>Store</th><th>Entity</th><th>Reason</th><th className="r">Rows</th></tr></thead>
                <tbody>{reasons.map((r) => <tr key={`${r.org_code}${r.entity}${r.reason}`}><td>{r.org_code}</td><td>{r.entity}</td><td><code>{r.reason}</code></td><td className="r">{int(r.count)}</td></tr>)}</tbody></table>
            )}
            <p className="muted small">Rejected rows are kept with their reasons and never silently dropped. Valid rows in the same page still load.</p>
          </section>
        </>
      )}
      {configuring ? <ConfigureDialog conn={configuring} onCancel={() => setConfiguring(null)} onSubmit={(f) => saveConfig(configuring, f)} /> : null}
      {mfaFor ? <MfaDialog onDone={mfaFor} onCancel={() => { setMfaFor(null); setFlash({ tone: "bad", text: "Cancelled: the action needs multi-factor authentication." }); }} /> : null}
    </>
  );
}
