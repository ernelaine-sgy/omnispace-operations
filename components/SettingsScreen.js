"use client";

import { useMemo, useState } from "react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner } from "./DataSourceBar";
import MfaPanel from "./MfaPanel";
import { useAuth } from "../lib/auth";
import { SYSTEM_SETTING_SPECS, apiRpc, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";

function validateSettingInput(spec, rawVal) {
  if (spec.type === "readonly") return { ok: true, value: spec.defaultValue };
  if (spec.type === "boolean") return { ok: true, value: Boolean(rawVal) };
  if (spec.type === "select") return { ok: true, value: String(rawVal) };
  if (spec.type === "text") {
    const trimmed = String(rawVal || "").trim();
    if (trimmed.length < spec.minLen || trimmed.length > spec.maxLen) {
      return { ok: false, error: `${spec.label} must be ${spec.minLen}–${spec.maxLen} characters.` };
    }
    return { ok: true, value: String(rawVal) };
  }
  const num = Number(rawVal);
  if (!Number.isFinite(num) || num < spec.min || num > spec.max) {
    return { ok: false, error: `${spec.label} must be between ${spec.min} and ${spec.max}.` };
  }
  if (spec.type === "int" && !Number.isInteger(num)) {
    return { ok: false, error: `${spec.label} must be a whole number.` };
  }
  return { ok: true, value: num };
}

export default function SettingsScreen() {
  const { aal, displayName, role, isDemoAuth } = useAuth();
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const initialDemo = useMemo(() => createDemoStore(today), [today]);

  const [prefs, setPrefs] = useState(() => ({
    ...initialDemo.preferences,
    full_name: displayName || initialDemo.preferences.full_name,
  }));
  const [settings, setSettings] = useState(() => ({ ...initialDemo.settings }));
  const [busyKey, setBusyKey] = useState("");
  const [feedback, setFeedback] = useState({ tone: "", text: "" });

  async function savePreferences(e) {
    e.preventDefault();
    setBusyKey("prefs");
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setFeedback({ tone: "good", text: "Saved personal preferences in demo preview." });
      } else {
        await apiRpc("update_my_preferences", {
          p_full_name: prefs.full_name.trim() || null,
          p_display_currency: prefs.display_currency,
          p_theme: prefs.theme,
          p_timezone: prefs.timezone.trim() || "Asia/Manila",
          p_default_date_range: prefs.default_date_range,
        });
        setFeedback({ tone: "good", text: "Personal preferences saved." });
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Preferences")?.text || "Could not save preferences." });
    } finally {
      setBusyKey("");
    }
  }

  async function saveSetting(spec) {
    const check = validateSettingInput(spec, settings[spec.key]);
    if (!check.ok) {
      setFeedback({ tone: "bad", text: check.error });
      return;
    }
    setBusyKey(spec.key);
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setSettings((prev) => ({ ...prev, [spec.key]: check.value }));
        setFeedback({ tone: "good", text: `Updated ${spec.label} (demo).` });
      } else {
        await apiRpc("admin_update_setting", {
          p_key: spec.key,
          p_value: check.value,
        });
        setFeedback({ tone: "good", text: `Updated ${spec.label} and recorded an audit event.` });
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, spec.label)?.text || "Could not update setting." });
    } finally {
      setBusyKey("");
    }
  }

  return (
    <>
      <PageHeader
        title="Settings"
        subtitle="Personal display preferences and audited platform configuration (Super Admin)"
      />

      <DataSourceBar
        source={source}
        setSource={setSource}
        note="Allow-listed keys validated by app.validate_setting()"
      />
      {source === "demo" ? <DemoBanner actionNote="settings changes stay in your browser" /> : null}

      {feedback.text ? (
        <div className={`card feedback ${feedback.tone}`} role="status">
          {feedback.text}
        </div>
      ) : null}

      {source === "warehouse" ? (
        <section className="card" role="note">
          <p className="muted small">
            <strong>Note on live reads:</strong> Only the <code>api</code> schema is exposed to the browser, so
            current values in <code>app.system_settings</code> are not pre-loaded here (baseline defaults are shown).
            Saving any setting calls <code>api.admin_update_setting</code> directly and writes to the audit log.
          </p>
        </section>
      ) : null}

      <section className="card">
        <div className="section-head">
          <h2>My Preferences</h2>
        </div>
        <form className="form-grid" onSubmit={savePreferences}>
          <label>
            Full name
            <input
              type="text"
              value={prefs.full_name}
              onChange={(e) => setPrefs((p) => ({ ...p, full_name: e.target.value }))}
            />
          </label>
          <label>
            Display currency
            <select
              value={prefs.display_currency}
              onChange={(e) => setPrefs((p) => ({ ...p, display_currency: e.target.value }))}
            >
              <option value="PHP">PHP (Philippine Peso)</option>
              <option value="USD">USD (US Dollar)</option>
            </select>
          </label>
          <label>
            Theme
            <select value={prefs.theme} onChange={(e) => setPrefs((p) => ({ ...p, theme: e.target.value }))}>
              <option value="system">System</option>
              <option value="light">Light</option>
              <option value="dark">Dark</option>
            </select>
          </label>
          <label>
            Timezone
            <input
              type="text"
              value={prefs.timezone}
              onChange={(e) => setPrefs((p) => ({ ...p, timezone: e.target.value }))}
            />
          </label>
          <label>
            Default date range
            <select
              value={prefs.default_date_range}
              onChange={(e) => setPrefs((p) => ({ ...p, default_date_range: e.target.value }))}
            >
              <option value="last_7_days">Last 7 days</option>
              <option value="last_30_days">Last 30 days</option>
              <option value="last_90_days">Last 90 days</option>
              <option value="last_365_days">Last 12 months</option>
            </select>
          </label>
          <div className="olap-row" style={{ alignSelf: "end" }}>
            <button type="submit" disabled={busyKey === "prefs"}>
              {busyKey === "prefs" ? "Saving…" : "Save preferences"}
            </button>
          </div>
        </form>
      </section>

      {role === "super_admin" && !isDemoAuth && source !== "demo" ? (
        <section className="card" aria-label="Two-step verification">
          <div className="section-head">
            <h2>Two-step verification</h2>
            <span className={`muted small`}>
              This session: {aal === "aal2" ? "verified with your authenticator app" : "signed in with password only"}
            </span>
          </div>
          <p className="muted small">
            A code from an authenticator app (Google Authenticator, 1Password, Authy) protects the platform if a Super
            Admin password is stolen. Enrol your app here, verify this session, then switch on{" "}
            <strong>Require two-step verification for Super Admin changes</strong> below. Each Super Admin should enrol
            before it is switched on.
          </p>
          {aal === "aal2" ? (
            <p className="small">This session is verified. You can switch the requirement on or off below.</p>
          ) : (
            <MfaPanel />
          )}
        </section>
      ) : null}

      <section className="card">
        <div className="section-head">
          <h2>Platform Settings (Super Admin)</h2>
        </div>
        <div className="settings-list">
          {SYSTEM_SETTING_SPECS.map((spec) => (
            <div key={spec.key} className="setting-row">
              <div className="setting-meta">
                <div>
                  <strong>{spec.label}</strong> <code className="small">{spec.key}</code>
                </div>
                <div className="muted small">{spec.help}</div>
              </div>
              <div className="setting-control">
                {spec.type === "readonly" ? (
                  <input type="text" value={settings[spec.key]} disabled aria-label={spec.label} />
                ) : spec.type === "boolean" ? (
                  <label className="olap-check">
                    <input
                      type="checkbox"
                      checked={Boolean(settings[spec.key])}
                      onChange={(e) => setSettings((s) => ({ ...s, [spec.key]: e.target.checked }))}
                    />
                    {settings[spec.key] ? "Enabled" : "Disabled"}
                  </label>
                ) : spec.type === "select" ? (
                  <select
                    aria-label={spec.label}
                    value={settings[spec.key]}
                    onChange={(e) => setSettings((s) => ({ ...s, [spec.key]: e.target.value }))}
                  >
                    {spec.options.map((o) => (
                      <option key={o.value} value={o.value}>
                        {o.label}
                      </option>
                    ))}
                  </select>
                ) : spec.type === "text" ? (
                  <input
                    type="text"
                    aria-label={spec.label}
                    value={settings[spec.key]}
                    onChange={(e) => setSettings((s) => ({ ...s, [spec.key]: e.target.value }))}
                  />
                ) : (
                  <input
                    type="number"
                    aria-label={spec.label}
                    min={spec.min}
                    max={spec.max}
                    step={spec.step || "1"}
                    value={settings[spec.key]}
                    onChange={(e) => setSettings((s) => ({ ...s, [spec.key]: e.target.value }))}
                  />
                )}
                {spec.type !== "readonly" ? (
                  <button
                    type="button"
                    className="olap-small-btn"
                    disabled={busyKey === spec.key}
                    onClick={() => saveSetting(spec)}
                  >
                    {busyKey === spec.key ? "Saving…" : "Save"}
                  </button>
                ) : null}
              </div>
            </div>
          ))}
        </div>
      </section>
    </>
  );
}
