"use client";

// Executive Action Center (Enterprise BI specification 12; your brief: Executive Action Center). One place to go from
// "something changed" to "someone owns the fix and we measured the result":
//   Insights  rule-based findings with evidence, an Investigate view (profit bridge and transactions), acknowledge,
//             dismiss as a false positive (with a reason), or turn into an action.
//   Actions   owner, due date, decision, status, and the measured outcome against the baseline taken when it began.
//   Rules     the thresholds behind the insights; Super Admins change them (MFA) and can run them on demand.
// Every change goes through an audited database function; nothing here orders stock or moves money.

import Link from "next/link";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { BellRing, CircleAlert, ClipboardCheck, ListChecks, Play, RefreshCw, SlidersHorizontal, X } from "lucide-react";
import { Badge, CardHead, Kpi, PageTitle } from "./ui";
import ProfitBridgePanel from "./ProfitBridgePanel";
import { apiRpc, apiSelect, explainApiError, manilaToday } from "../lib/platform";
import { useAuth } from "../lib/auth";
import { countFmt, dateTimeLabel, dayLabel, displayMoney, pctValue } from "../lib/format";
import {
  ACTION_PRIORITY_LABEL,
  ACTION_STATUS_LABEL,
  AUDIENCE_LABEL,
  INSIGHT_STATUS_LABEL,
  SEVERITY_LABEL,
  SEVERITY_TONE,
  defaultDue,
  dueLabel,
  filterInsights,
  groupActions,
  insightCounts,
  outcomeVerdict,
  sortInsights,
  suggestedActionTitle,
} from "../lib/decision.js";

const EVIDENCE_LABELS = {
  current: "Net sales, latest window",
  previous: "Net sales, window before",
  change_pct: "Change",
  current_margin_pct: "Margin, latest window",
  previous_margin_pct: "Margin, window before",
  current_gross_profit: "Gross profit, latest window",
  previous_gross_profit: "Gross profit, window before",
  share_of_sales_pct: "Share of organization sales",
  current_from: "Latest window from",
  current_to: "Latest window to",
  previous_from: "Window before from",
  previous_to: "Window before to",
  snapshot_date: "Stock count date",
  products: "Products",
  out_of_stock: "Already out of stock",
  value: "Stock value",
  share_of_stock_value_pct: "Share of stock value",
  target: "Monthly target",
  actual: "Net sales so far",
  days_done: "Days with data",
  days_in_month: "Days in month",
  pace_pct: "Pace against target",
  month: "Month",
  last_success_at: "Last good sync",
  failed_at: "Failed at",
  error_code: "Error",
  hours: "Hours since",
  last_sales_day: "Newest sales day",
  records: "Records held",
  oldest: "Oldest held since",
  days: "Days that differ",
  first_day: "First day",
  last_day: "Last day",
  difference: "Total difference",
  category: "Category",
};
const MONEY_KEYS = /^(current|previous|current_gross_profit|previous_gross_profit|value|target|actual|difference)$/;

function formatEvidence(key, v) {
  if (v == null) return "–";
  if (/_pct$/.test(key)) return pctValue(v);
  if (MONEY_KEYS.test(key)) return displayMoney(v);
  if (/_(from|to|day|date)$|^(oldest|first_day|last_day)$/.test(key) && /^\d{4}-\d{2}-\d{2}/.test(String(v))) return dayLabel(String(v).slice(0, 10));
  if (key === "last_success_at" || key === "failed_at") return dateTimeLabel(v);
  if (typeof v === "number") return countFmt(v);
  return String(v);
}

function Dialog({ title, onClose, children, wide = false, labelledBy }) {
  const ref = useRef(null);
  useEffect(() => {
    if (ref.current && !ref.current.open) ref.current.showModal();
  }, []);
  const close = () => {
    ref.current?.close();
    onClose();
  };
  return (
    <dialog ref={ref} className={`modal ${wide ? "modal-wide" : ""}`} aria-labelledby={labelledBy} onCancel={(e) => (e.preventDefault(), close())}>
      <div className="modal-head">
        <h2 id={labelledBy}>{title}</h2>
        <button type="button" className="icon-btn" aria-label="Close" onClick={close}>
          <X size={18} aria-hidden="true" />
        </button>
      </div>
      {children}
    </dialog>
  );
}

function Timeline({ insightId, actionId, reloadKey }) {
  const [events, setEvents] = useState(null);
  useEffect(() => {
    const filters = [insightId ? { op: "eq", col: "insight_id", val: insightId } : { op: "eq", col: "action_id", val: actionId }];
    apiSelect("v_action_events", { order: "occurred_at", ascending: true, limit: 200, filters })
      .then(setEvents)
      .catch(() => setEvents([]));
  }, [insightId, actionId, reloadKey]);
  if (!events) return <p className="muted small">Loading the history…</p>;
  if (!events.length) return <p className="muted small">No history yet.</p>;
  const label = {
    detected: "Detected",
    acknowledged: "Marked as seen",
    dismissed_false_positive: "Dismissed as a false positive",
    condition_cleared: "Condition no longer detected",
    action_created: "Action created",
    action_updated: "Action updated",
    decision_recorded: "Decision recorded",
    comment: "Comment",
    action_cancelled: "Action cancelled",
    action_done: "Action closed as done",
  };
  return (
    <ol className="timeline">
      {events.map((e) => (
        <li key={e.event_id}>
          <strong>{label[e.event_type] || e.event_type}</strong>
          <span className="muted small">
            {e.actor_name} · {dateTimeLabel(e.occurred_at)}
          </span>
          {e.note ? <p>{e.note}</p> : null}
        </li>
      ))}
    </ol>
  );
}

function ActionForm({ insight, people, today, onDone, me }) {
  const [title, setTitle] = useState(suggestedActionTitle(insight));
  const [owner, setOwner] = useState(me || people[0]?.id || "");
  const [due, setDue] = useState(defaultDue(today, insight?.severity));
  const [priority, setPriority] = useState(insight?.severity === "high" || insight?.severity === "critical" ? "high" : "medium");
  const [description, setDescription] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);
  async function submit(e) {
    e.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const id = await apiRpc("action_create", {
        p_title: title,
        p_owner_id: owner,
        p_due_date: due,
        p_insight_id: insight?.insight_id ?? null,
        p_description: description || null,
        p_priority: priority,
      });
      onDone(id);
    } catch (err) {
      setError(explainApiError(err, "Creating an action").text);
    } finally {
      setBusy(false);
    }
  }
  return (
    <form className="form-grid" onSubmit={submit}>
      <label className="field full-span">
        <span>What will be done</span>
        <input value={title} onChange={(e) => setTitle(e.target.value)} required minLength={3} maxLength={200} />
      </label>
      <label className="field">
        <span>Owner</span>
        <select value={owner} onChange={(e) => setOwner(e.target.value)} required>
          {people.map((p) => (
            <option key={p.id} value={p.id}>
              {p.full_name}
            </option>
          ))}
        </select>
      </label>
      <label className="field">
        <span>Due date</span>
        <input type="date" value={due} min={today} onChange={(e) => setDue(e.target.value)} required />
      </label>
      <label className="field">
        <span>Priority</span>
        <select value={priority} onChange={(e) => setPriority(e.target.value)}>
          {Object.entries(ACTION_PRIORITY_LABEL).map(([k, l]) => (
            <option key={k} value={k}>
              {l}
            </option>
          ))}
        </select>
      </label>
      <label className="field full-span">
        <span>Notes for the owner (optional)</span>
        <textarea rows={3} value={description} onChange={(e) => setDescription(e.target.value)} maxLength={4000} />
      </label>
      {insight ? (
        <p className="fine-print full-span">
          The measure behind this insight is recorded now as the baseline, so closing the action can show what changed.
        </p>
      ) : null}
      {error ? (
        <p className="form-error full-span" role="alert">
          {error}
        </p>
      ) : null}
      <div className="modal-actions full-span">
        <button type="submit" className="btn btn-primary" disabled={busy || !owner}>
          {busy ? "Saving…" : "Create action"}
        </button>
      </div>
    </form>
  );
}

function InsightDetail({ insight, people, today, me, onChanged, onClose }) {
  const [mode, setMode] = useState("view");
  const [reason, setReason] = useState("");
  const [error, setError] = useState(null);
  const [busy, setBusy] = useState(false);
  const [reload, setReload] = useState(0);
  const inv = insight.investigate || {};
  const active = ["open", "acknowledged", "in_action"].includes(insight.status);

  async function run(fn, args, label) {
    setBusy(true);
    setError(null);
    try {
      await apiRpc(fn, args);
      setReload((n) => n + 1);
      onChanged();
      setMode("view");
    } catch (err) {
      setError(explainApiError(err, label).text);
    } finally {
      setBusy(false);
    }
  }

  const evidence = Object.entries(insight.evidence || {}).filter(([k]) => k !== "top");
  const top = Array.isArray(insight.evidence?.top) ? insight.evidence.top : null;

  return (
    <Dialog title={insight.title} onClose={onClose} wide labelledBy="insight-title">
      <div className="insight-head">
        <Badge tone={SEVERITY_TONE[insight.severity]}>{SEVERITY_LABEL[insight.severity]}</Badge>
        <Badge tone="neutral">{INSIGHT_STATUS_LABEL[insight.status]}</Badge>
        <span className="muted small">
          {insight.org_name} · {AUDIENCE_LABEL[insight.audience]} · first seen {dateTimeLabel(insight.first_detected_at)} · checked {insight.detection_count} time
          {insight.detection_count === 1 ? "" : "s"}
        </span>
      </div>
      <p className="insight-summary">{insight.summary}</p>
      {insight.impact_php != null ? (
        <p className="small">
          Estimated amount at stake: <strong>{displayMoney(insight.impact_php)}</strong>
        </p>
      ) : null}
      {!insight.condition_active && insight.status === "in_action" ? (
        <p className="info-banner">The condition is no longer detected. Close the action with its outcome when you are ready.</p>
      ) : null}

      <h3 className="section-label">Evidence</h3>
      <div className="detail-grid">
        {evidence.map(([k, v]) => (
          <div key={k}>
            <span>{EVIDENCE_LABELS[k] || k.replace(/_/g, " ")}</span>
            <strong>{formatEvidence(k, v)}</strong>
          </div>
        ))}
      </div>
      {top ? (
        <div className="table-wrap mt-3" tabIndex={0} role="region" aria-label="Products behind this insight">
          <table>
            <thead>
              <tr>
                <th scope="col">Product</th>
                <th scope="col" className="r">Available</th>
                <th scope="col" className="r">Sold, 30 days</th>
                <th scope="col" className="r">Days of cover</th>
                <th scope="col" className="r">Stock value</th>
              </tr>
            </thead>
            <tbody>
              {top.map((t) => (
                <tr key={t.product}>
                  <th scope="row" className="wrap-cell">
                    {t.product}
                  </th>
                  <td className="r">{countFmt(t.available)}</td>
                  <td className="r">{countFmt(t.sold_30d)}</td>
                  <td className="r">{t.days_of_cover == null ? "No sales" : Number(t.days_of_cover).toFixed(1)}</td>
                  <td className="r">{t.value == null ? "N/A" : displayMoney(t.value)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : null}

      <h3 className="section-label">Investigate</h3>
      {inv.view === "bridge" && inv.from && inv.to ? (
        <ProfitBridgePanel
          from={inv.from}
          to={inv.to}
          prevFrom={inv.prev_from}
          prevTo={inv.prev_to}
          orgCodes={inv.org ? [inv.org] : null}
          filters={inv.filters || {}}
          groupBy={inv.group_by || "category"}
          title="What moved gross profit"
          compact
        />
      ) : inv.view === "stock" ? (
        <p>
          <Link className="btn btn-outline" href={`/organizations?org=${encodeURIComponent(inv.org || "")}`}>
            Open {insight.org_name}'s stock
          </Link>
        </p>
      ) : inv.view === "integration" ? (
        <p>
          <Link className="btn btn-outline" href="/admin/dashboard?tab=connections">
            Open Connections &amp; Sync
          </Link>{" "}
          <span className="muted small">(Super Admins)</span>
        </p>
      ) : (
        <p className="muted small">No investigation view for this kind of insight.</p>
      )}

      <h3 className="section-label">History</h3>
      <Timeline insightId={insight.insight_id} reloadKey={reload} />

      {error ? (
        <p className="form-error" role="alert">
          {error}
        </p>
      ) : null}

      {mode === "act" ? (
        <>
          <h3 className="section-label">New action</h3>
          <ActionForm
            insight={insight}
            people={people}
            today={today}
            me={me}
            onDone={() => {
              setReload((n) => n + 1);
              onChanged();
              setMode("view");
            }}
          />
        </>
      ) : mode === "dismiss" ? (
        <form
          className="form-grid"
          onSubmit={(e) => {
            e.preventDefault();
            run("insight_dismiss", { p_insight_id: insight.insight_id, p_reason: reason }, "Dismissing");
          }}
        >
          <label className="field full-span">
            <span>Why is this a false positive?</span>
            <textarea rows={2} value={reason} onChange={(e) => setReason(e.target.value)} minLength={3} maxLength={1000} required />
          </label>
          <p className="fine-print full-span">The same condition will not be raised again for a while (set per rule), and the dismissal is recorded.</p>
          <div className="modal-actions full-span">
            <button type="button" className="btn btn-ghost" onClick={() => setMode("view")}>
              Back
            </button>
            <button type="submit" className="btn btn-danger" disabled={busy}>
              Dismiss insight
            </button>
          </div>
        </form>
      ) : active ? (
        <div className="modal-actions">
          {insight.status === "open" ? (
            <button type="button" className="btn btn-outline" disabled={busy} onClick={() => run("insight_acknowledge", { p_insight_id: insight.insight_id }, "Marking as seen")}>
              Mark as seen
            </button>
          ) : null}
          {insight.status !== "in_action" ? (
            <button type="button" className="btn btn-ghost" onClick={() => setMode("dismiss")}>
              Dismiss
            </button>
          ) : null}
          <button type="button" className="btn btn-primary" onClick={() => setMode("act")}>
            {insight.status === "in_action" ? "Add another action" : "Create action"}
          </button>
        </div>
      ) : null}
    </Dialog>
  );
}

function ActionDetail({ action, people, today, onChanged, onClose }) {
  const [mode, setMode] = useState("view");
  const [text, setText] = useState("");
  const [owner, setOwner] = useState(action.owner_id);
  const [due, setDue] = useState(action.due_date);
  const [error, setError] = useState(null);
  const [busy, setBusy] = useState(false);
  const [reload, setReload] = useState(0);
  const [closed, setClosed] = useState(null);
  const openNow = action.status === "open" || action.status === "in_progress";
  const verdict = outcomeVerdict(closed ? { ...action, outcome: closed } : action);
  const fmt = (v) => (v == null ? "–" : action.metric_unit === "PHP" ? displayMoney(v) : action.metric_unit === "percent" ? pctValue(v) : countFmt(v));

  async function run(fn, args, label, after) {
    setBusy(true);
    setError(null);
    try {
      const res = await apiRpc(fn, args);
      setReload((n) => n + 1);
      onChanged();
      setMode("view");
      setText("");
      after && after(res);
    } catch (err) {
      setError(explainApiError(err, label).text);
    } finally {
      setBusy(false);
    }
  }
  const due_ = dueLabel(action.due_date, today, action.status);

  return (
    <Dialog title={action.title} onClose={onClose} wide labelledBy="action-title">
      <div className="insight-head">
        <Badge tone={action.status === "done" ? "success" : action.status === "cancelled" ? "neutral" : "info"}>{ACTION_STATUS_LABEL[action.status]}</Badge>
        <Badge tone={action.priority === "high" ? "danger" : "neutral"}>{ACTION_PRIORITY_LABEL[action.priority]} priority</Badge>
        {due_ ? <Badge tone={due_.tone}>{due_.text}</Badge> : null}
      </div>
      <div className="detail-grid">
        <div>
          <span>Owner</span>
          <strong>{action.owner_name}</strong>
        </div>
        <div>
          <span>Due</span>
          <strong>{dayLabel(action.due_date)}</strong>
        </div>
        <div>
          <span>Organization</span>
          <strong>{action.org_name || "Group-wide"}</strong>
        </div>
        <div>
          <span>Raised by</span>
          <strong>{action.created_by_name}</strong>
        </div>
      </div>
      <div className="detail-grid detail-grid-one">
        {action.insight_title ? (
          <div>
            <span>From the insight</span>
            <strong>{action.insight_title}</strong>
          </div>
        ) : null}
        {action.description ? (
          <div>
            <span>Notes</span>
            <p>{action.description}</p>
          </div>
        ) : null}
        <div>
          <span>Decision</span>
          {action.decision ? <p>{action.decision}</p> : <p className="muted">No decision recorded yet.</p>}
        </div>
      </div>

      {action.metric_code ? (
        <>
          <h3 className="section-label">Measured result: {action.metric_name}</h3>
          <div className="detail-grid">
            <div>
              <span>
                Baseline ({action.baseline?.from ? `${dayLabel(action.baseline.from)} – ${dayLabel(action.baseline.to)}` : "not available"})
              </span>
              <strong>{fmt(action.baseline?.value)}</strong>
            </div>
            <div>
              <span>
                Outcome
                {(closed || action.outcome)?.from ? ` (${dayLabel((closed || action.outcome).from)} – ${dayLabel((closed || action.outcome).to)})` : ""}
              </span>
              <strong>{fmt((closed || action.outcome)?.value)}</strong>
            </div>
          </div>
          <div className="detail-grid detail-grid-one">
            <div>
              <span>Result</span>
              <strong className={verdict.state === "improved" ? "health-ok" : verdict.state === "worse" ? "error" : ""}>
                {verdict.text}
                {verdict.change != null && verdict.state !== "no_new_data" ? ` (${verdict.change >= 0 ? "+" : "−"}${fmt(Math.abs(verdict.change))})` : ""}
              </strong>
            </div>
          </div>
        </>
      ) : null}
      {action.outcome_note ? (
        <p className="small mt-2">
          <strong>Closing note:</strong> {action.outcome_note}
        </p>
      ) : null}

      <h3 className="section-label">History</h3>
      <Timeline actionId={action.action_id} reloadKey={reload} />

      {error ? (
        <p className="form-error" role="alert">
          {error}
        </p>
      ) : null}

      {openNow && mode === "view" ? (
        <div className="modal-actions">
          {action.status === "open" ? (
            <button type="button" className="btn btn-outline" disabled={busy} onClick={() => run("action_update", { p_action_id: action.action_id, p_status: "in_progress" }, "Starting")}>
              Start work
            </button>
          ) : null}
          <button type="button" className="btn btn-outline" onClick={() => setMode("decision")}>
            Record decision
          </button>
          <button type="button" className="btn btn-outline" onClick={() => setMode("edit")}>
            Reassign or move date
          </button>
          <button type="button" className="btn btn-ghost" onClick={() => setMode("cancel")}>
            Cancel action
          </button>
          <button type="button" className="btn btn-primary" onClick={() => setMode("close")}>
            Close as done
          </button>
        </div>
      ) : null}
      {mode === "decision" || mode === "close" || mode === "cancel" ? (
        <form
          className="form-grid"
          onSubmit={(e) => {
            e.preventDefault();
            if (mode === "decision") run("action_update", { p_action_id: action.action_id, p_decision: text }, "Recording the decision");
            else if (mode === "cancel") run("action_update", { p_action_id: action.action_id, p_status: "cancelled", p_note: text }, "Cancelling");
            else run("action_close", { p_action_id: action.action_id, p_outcome_note: text }, "Closing", (res) => setClosed(res && Object.keys(res).length ? res : null));
          }}
        >
          <label className="field full-span">
            <span>{mode === "decision" ? "What was decided" : mode === "cancel" ? "Why is it cancelled" : "What was done, and what changed"}</span>
            <textarea rows={3} value={text} onChange={(e) => setText(e.target.value)} minLength={3} maxLength={4000} required />
          </label>
          {mode === "close" && action.metric_code ? (
            <p className="fine-print full-span">Closing measures {action.metric_name.toLowerCase()} again over the same number of days, up to the organization's newest data.</p>
          ) : null}
          <div className="modal-actions full-span">
            <button type="button" className="btn btn-ghost" onClick={() => setMode("view")}>
              Back
            </button>
            <button type="submit" className={`btn ${mode === "cancel" ? "btn-danger" : "btn-primary"}`} disabled={busy}>
              {mode === "decision" ? "Save decision" : mode === "cancel" ? "Cancel action" : "Close as done"}
            </button>
          </div>
        </form>
      ) : null}
      {mode === "edit" ? (
        <form
          className="form-grid"
          onSubmit={(e) => {
            e.preventDefault();
            run("action_update", { p_action_id: action.action_id, p_owner_id: owner, p_due_date: due }, "Saving");
          }}
        >
          <label className="field">
            <span>Owner</span>
            <select value={owner} onChange={(e) => setOwner(e.target.value)}>
              {people.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.full_name}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            <span>Due date</span>
            <input type="date" value={due} min={today} onChange={(e) => setDue(e.target.value)} />
          </label>
          <div className="modal-actions full-span">
            <button type="button" className="btn btn-ghost" onClick={() => setMode("view")}>
              Back
            </button>
            <button type="submit" className="btn btn-primary" disabled={busy}>
              Save
            </button>
          </div>
        </form>
      ) : null}
    </Dialog>
  );
}

function RulesPanel({ rules, isAdmin, onChanged }) {
  const [edit, setEdit] = useState(null);
  const [params, setParams] = useState({});
  const [enabled, setEnabled] = useState(true);
  const [error, setError] = useState(null);
  const [busy, setBusy] = useState(false);
  const [ran, setRan] = useState(null);

  async function save(e) {
    e.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const numeric = Object.fromEntries(Object.entries(params).map(([k, v]) => [k, Number(v)]));
      await apiRpc("admin_set_insight_rule", { p_rule_code: edit.rule_code, p_enabled: enabled, p_params: numeric });
      setEdit(null);
      onChanged();
    } catch (err) {
      setError(explainApiError(err, "Changing a rule").text);
    } finally {
      setBusy(false);
    }
  }
  async function runNow() {
    setBusy(true);
    setError(null);
    try {
      setRan(await apiRpc("admin_evaluate_insights"));
      onChanged();
    } catch (err) {
      setError(explainApiError(err, "Running the rules").text);
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="card">
      <CardHead
        title="Insight rules"
        subtitle="Each rule checks every organization after every warehouse load, at that organization's newest day of data"
        action={
          isAdmin ? (
            <button type="button" className="btn btn-outline" onClick={runNow} disabled={busy}>
              <Play size={16} aria-hidden="true" /> Run rules now
            </button>
          ) : null
        }
      />
      {ran ? (
        <p className="info-banner" role="status">
          Checked {ran.signals} condition{ran.signals === 1 ? "" : "s"}: {ran.new} new, {ran.refreshed} still present, {ran.cleared} cleared, {ran.suppressed} held back after a dismissal.
        </p>
      ) : null}
      {error ? (
        <p className="form-error" role="alert">
          {error}
        </p>
      ) : null}
      <div className="table-wrap" tabIndex={0} role="region" aria-label="Insight rules">
        <table>
          <thead>
            <tr>
              <th scope="col">Rule</th>
              <th scope="col">For</th>
              <th scope="col">Settings</th>
              <th scope="col">State</th>
              {isAdmin ? <th scope="col" /> : null}
            </tr>
          </thead>
          <tbody>
            {rules.map((r) => (
              <tr key={r.rule_code}>
                <th scope="row" className="wrap-cell">
                  {r.rule_name}
                  <small>{r.description}</small>
                </th>
                <td>{AUDIENCE_LABEL[r.audience]}</td>
                <td className="wrap-cell small">
                  {Object.entries(r.params || {})
                    .map(([k, v]) => `${k.replace(/_/g, " ")} ${v}`)
                    .join(" · ")}
                </td>
                <td>{r.enabled ? <Badge tone="success">On</Badge> : <Badge tone="neutral">Off</Badge>}</td>
                {isAdmin ? (
                  <td>
                    <button
                      type="button"
                      className="btn btn-ghost"
                      onClick={() => {
                        setEdit(r);
                        setParams(r.params || {});
                        setEnabled(r.enabled);
                        setError(null);
                      }}
                    >
                      Change
                    </button>
                  </td>
                ) : null}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!isAdmin ? <p className="fine-print">Super Admins change these thresholds. Changes need a verified MFA session and are recorded in the audit log.</p> : null}
      {edit ? (
        <Dialog title={`Change rule: ${edit.rule_name}`} onClose={() => setEdit(null)} labelledBy="rule-title">
          <form className="form-grid" onSubmit={save}>
            <label className="toggle-row full-span">
              <input type="checkbox" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} /> Rule is on
            </label>
            {Object.entries(params).map(([k, v]) => (
              <label key={k} className="field">
                <span>{k.replace(/_/g, " ")}</span>
                <input type="number" min={0} max={100000} step="any" value={v} onChange={(e) => setParams({ ...params, [k]: e.target.value })} required />
              </label>
            ))}
            {error ? (
              <p className="form-error full-span" role="alert">
                {error}
              </p>
            ) : null}
            <div className="modal-actions full-span">
              <button type="submit" className="btn btn-primary" disabled={busy}>
                Save rule
              </button>
            </div>
          </form>
        </Dialog>
      ) : null}
    </section>
  );
}

export default function ActionCenterScreen({ initialInsight = null, initialAction = null, initialTab = "insights" }) {
  const { role, userId } = useAuth();
  const isAdmin = role === "super_admin";
  const today = useMemo(() => manilaToday(), []);
  const [tab, setTab] = useState(initialAction ? "actions" : initialTab);
  const [state, setState] = useState({ status: "loading" });
  const [filters, setFilters] = useState(() => ({
    status: "active",
    severity: "all",
    org: "all",
    audience: role === "executive" ? "business" : "all",
  }));
  useEffect(() => {
    if (role === "executive") setFilters((f) => (f.audience === "all" ? { ...f, audience: "business" } : f));
  }, [role]);
  const [openInsight, setOpenInsight] = useState(null);
  const [openAction, setOpenAction] = useState(null);
  const [newAction, setNewAction] = useState(false);
  const [mine, setMine] = useState(false);
  const opened = useRef(false);

  const load = useCallback(async (quiet = false) => {
    if (!quiet) setState((s) => ({ ...s, status: "loading" }));
    try {
      const [insights, actions, people, rules] = await Promise.all([
        apiSelect("v_insights", { order: "last_detected_at", ascending: false, limit: 1000 }),
        apiSelect("v_actions", { order: "due_date", ascending: true, limit: 1000 }),
        apiSelect("v_assignable_people", { order: "full_name", ascending: true, limit: 500 }),
        apiSelect("v_insight_rules", { order: "rule_code", ascending: true, limit: 100 }),
      ]);
      setState({ status: "ready", insights, actions, people, rules });
    } catch (error) {
      setState({ status: "error", error: explainApiError(error, "The Action Center") });
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  // Open the insight or action named in the link (from a notification), once.
  useEffect(() => {
    if (opened.current || state.status !== "ready") return;
    opened.current = true;
    if (initialInsight) setOpenInsight(Number(initialInsight));
    if (initialAction) setOpenAction(Number(initialAction));
  }, [state.status, initialInsight, initialAction]);

  const insights = state.insights || [];
  const actions = state.actions || [];
  const counts = insightCounts(insights);
  const shown = sortInsights(filterInsights(insights, filters));
  const stores = [...new Map(insights.map((i) => [i.org_code, i.org_name])).entries()];
  const groups = groupActions(mine ? actions.filter((a) => a.owner_id === userId) : actions, today);
  const insightOpen = insights.find((i) => i.insight_id === openInsight);
  const actionOpen = actions.find((a) => a.action_id === openAction);

  return (
    <>
      <PageTitle
        title="Action Center"
        subtitle="What the data says needs attention, who is acting on it, and what changed as a result."
        actions={
          <button type="button" className="btn btn-outline" onClick={() => load()} disabled={state.status === "loading"}>
            <RefreshCw size={16} aria-hidden="true" /> Refresh
          </button>
        }
      />
      {state.status === "error" ? (
        <p className={state.error?.kind === "missing" ? "info-banner" : "form-error"} role="alert">
          {state.error?.text}
        </p>
      ) : null}
      {state.status === "loading" && !state.insights ? <p className="muted">Loading insights and actions…</p> : null}

      {state.insights ? (
        <>
          <div className="kpi-grid">
            <Kpi label="Open insights" value={countFmt(counts.active)} note={`${counts.high} high severity`} icon={BellRing} tone="purple" />
            <Kpi label="Waiting for an action" value={countFmt(counts.unassigned)} note="Open or seen, no action yet" icon={CircleAlert} tone="amber" />
            <Kpi
              label="Actions under way"
              value={countFmt(groups.open.length + groups.in_progress.length + groups.overdue.length)}
              note={groups.overdue.length ? `${groups.overdue.length} overdue` : "None overdue"}
              noteTone={groups.overdue.length ? "down" : "up"}
              icon={ListChecks}
              tone="teal"
            />
            <Kpi label="Estimated at stake" value={displayMoney(counts.atStake)} note="Across open insights that carry an amount" icon={ClipboardCheck} tone="blue" />
          </div>

          <div className="tab-row" role="tablist" aria-label="Action Center sections">
            {[
              ["insights", "Insights"],
              ["actions", "Actions"],
              ...(isAdmin ? [["rules", "Rules"]] : []),
            ].map(([k, l]) => (
              <button key={k} type="button" role="tab" aria-selected={tab === k} className={`btn ${tab === k ? "btn-primary" : "btn-outline"}`} onClick={() => setTab(k)}>
                {l}
              </button>
            ))}
          </div>

          {tab === "insights" ? (
            <section className="card">
              <div className="toolbar">
                <label className="field inline-field">
                  <span>Status</span>
                  <select value={filters.status} onChange={(e) => setFilters({ ...filters, status: e.target.value })}>
                    <option value="active">Needs attention</option>
                    <option value="resolved">Resolved</option>
                    <option value="dismissed">Dismissed</option>
                    <option value="cleared">Cleared</option>
                    <option value="all">All</option>
                  </select>
                </label>
                <label className="field inline-field">
                  <span>Severity</span>
                  <select value={filters.severity} onChange={(e) => setFilters({ ...filters, severity: e.target.value })}>
                    <option value="all">All</option>
                    {Object.entries(SEVERITY_LABEL)
                      .filter(([k]) => k !== "info")
                      .map(([k, l]) => (
                        <option key={k} value={k}>
                          {l}
                        </option>
                      ))}
                  </select>
                </label>
                <label className="field inline-field">
                  <span>Organization</span>
                  <select value={filters.org} onChange={(e) => setFilters({ ...filters, org: e.target.value })}>
                    <option value="all">All organizations</option>
                    {stores.map(([code, name]) => (
                      <option key={code} value={code}>
                        {name}
                      </option>
                    ))}
                  </select>
                </label>
                {isAdmin ? (
                  <label className="field inline-field">
                    <span>Kind</span>
                    <select value={filters.audience} onChange={(e) => setFilters({ ...filters, audience: e.target.value })}>
                      <option value="all">All</option>
                      <option value="business">Business</option>
                      <option value="data">Data quality</option>
                    </select>
                  </label>
                ) : null}
                <span className="result-count muted small" aria-live="polite">
                  {shown.length} shown
                </span>
              </div>
              {shown.length ? (
                <ul className="insight-list">
                  {shown.map((i) => (
                    <li key={i.insight_id}>
                      <button type="button" className={`insight-item sev-${i.severity}`} onClick={() => setOpenInsight(i.insight_id)}>
                        <span className="insight-badges">
                          <Badge tone={SEVERITY_TONE[i.severity]}>{SEVERITY_LABEL[i.severity]}</Badge>
                          <Badge tone="neutral">{INSIGHT_STATUS_LABEL[i.status]}</Badge>
                          {i.audience === "data" ? <Badge tone="info">Data quality</Badge> : null}
                        </span>
                        <strong>{i.title}</strong>
                        <span className="small">{i.summary}</span>
                        <span className="muted small">
                          {i.org_name} · last checked {dateTimeLabel(i.last_detected_at)}
                          {i.impact_php != null ? ` · ${displayMoney(i.impact_php)} at stake` : ""}
                          {i.open_actions ? ` · ${i.open_actions} action${i.open_actions === 1 ? "" : "s"} open` : ""}
                        </span>
                      </button>
                    </li>
                  ))}
                </ul>
              ) : (
                <div className="empty">
                  <ClipboardCheck size={28} aria-hidden="true" />
                  <p>{filters.status === "active" ? "Nothing needs attention with these filters." : "No insights match these filters."}</p>
                </div>
              )}
            </section>
          ) : null}

          {tab === "actions" ? (
            <section className="card">
              <div className="toolbar">
                <label className="toggle-row">
                  <input type="checkbox" checked={mine} onChange={(e) => setMine(e.target.checked)} /> Only actions I own
                </label>
                <span className="olap-spacer" />
                <button type="button" className="btn btn-primary" onClick={() => setNewAction(true)}>
                  New action
                </button>
              </div>
              {[
                ["overdue", "Overdue"],
                ["open", "To do"],
                ["in_progress", "In progress"],
                ["done", "Done"],
                ["cancelled", "Cancelled"],
              ].map(([k, l]) =>
                groups[k].length ? (
                  <div key={k} className="action-group">
                    <h3 className="section-label">
                      {l} <span className="muted">({groups[k].length})</span>
                    </h3>
                    <div className="table-wrap" tabIndex={0} role="region" aria-label={l}>
                      <table>
                        <thead>
                          <tr>
                            <th scope="col">Action</th>
                            <th scope="col">Organization</th>
                            <th scope="col">Owner</th>
                            <th scope="col">Due</th>
                            <th scope="col">Result</th>
                          </tr>
                        </thead>
                        <tbody>
                          {groups[k].map((a) => {
                            const v = outcomeVerdict(a);
                            const d = dueLabel(a.due_date, today, a.status);
                            return (
                              <tr key={a.action_id}>
                                <th scope="row" className="wrap-cell">
                                  <button type="button" className="btn-link" onClick={() => setOpenAction(a.action_id)}>
                                    {a.title}
                                  </button>
                                  <small>
                                    {ACTION_PRIORITY_LABEL[a.priority]} priority{a.decision ? " · decision recorded" : ""}
                                  </small>
                                </th>
                                <td>{a.org_name || "Group-wide"}</td>
                                <td>{a.owner_name}</td>
                                <td>
                                  {dayLabel(a.due_date)}
                                  {d ? <small className={d.tone === "danger" ? "error" : d.tone === "warning" ? "health-warn" : "muted"}>{d.text}</small> : null}
                                </td>
                                <td>{a.status === "done" ? <span className={v.state === "improved" ? "health-ok" : v.state === "worse" ? "error" : "muted"}>{v.text}</span> : <span className="muted">–</span>}</td>
                              </tr>
                            );
                          })}
                        </tbody>
                      </table>
                    </div>
                  </div>
                ) : null,
              )}
              {!actions.length ? (
                <div className="empty">
                  <ListChecks size={28} aria-hidden="true" />
                  <p>No actions yet. Open an insight and choose Create action, or start one here.</p>
                </div>
              ) : null}
            </section>
          ) : null}

          {isAdmin && tab === "rules" ? <RulesPanel rules={state.rules || []} isAdmin={isAdmin} onChanged={() => load(true)} /> : null}

          {insightOpen ? (
            <InsightDetail insight={insightOpen} people={state.people || []} today={today} me={userId} onChanged={() => load(true)} onClose={() => setOpenInsight(null)} />
          ) : null}
          {actionOpen ? <ActionDetail action={actionOpen} people={state.people || []} today={today} onChanged={() => load(true)} onClose={() => setOpenAction(null)} /> : null}
          {newAction ? (
            <Dialog title="New action" onClose={() => setNewAction(false)} labelledBy="new-action-title">
              <ActionForm
                insight={null}
                people={state.people || []}
                today={today}
                me={userId}
                onDone={(id) => {
                  setNewAction(false);
                  load(true).then(() => setOpenAction(Number(id)));
                }}
              />
            </Dialog>
          ) : null}
          <p className="fine-print mt-3">
            <SlidersHorizontal size={14} aria-hidden="true" />{" "}
            {isAdmin
              ? "Insights come from rules on warehouse data; they suggest where to look and never change anything in an organization's systems."
              : "Business insights highlight where organization performance needs attention and never alter organization systems."}
          </p>
        </>
      ) : null}
    </>
  );
}
