"use client";

import { useCallback, useEffect, useState } from "react";
import { MessageSquare, Send, FileUp } from "lucide-react";
import PageHeader from "./PageHeader";
import { DataSourceBar, DemoBanner, MissingSourceNotice, StatusBadge } from "./DataSourceBar";
import { useAuth } from "../lib/auth";
import { ROLES } from "../lib/config";
import { apiRpc, apiSelect, explainApiError } from "../lib/platform";
import { dateTimeLabel } from "../lib/format";

export default function CollaborationScreen() {
  const { role, orgCode } = useAuth();
  const [source, setSource] = useState("warehouse");
  const [tab, setTab] = useState("threads"); // threads | requests
  const [state, setState] = useState({ status: "loading", threads: [], requests: [], docs: [], error: null });
  const [activeThread, setActiveThread] = useState(null);
  const [messages, setMessages] = useState([]);
  const [replyText, setReplyText] = useState("");
  const [newThread, setNewThread] = useState({ org_code: orgCode || "PSG", title: "", category: "general", body: "" });
  const [newReq, setNewReq] = useState({ org_code: orgCode || "PSG", title: "", request_type: "backfill", description: "", due_date: "" });
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState({ tone: "", text: "" });

  const isStoreUser = role === ROLES.STORE_USER;
  const canApproveReq = role === ROLES.SUPER_ADMIN || role === ROLES.EXECUTIVE;

  const load = useCallback(async () => {
    setState((s) => ({ ...s, status: "loading", error: null }));
    if (source === "demo") {
      setState({
        status: "ready",
        threads: [
          { thread_id: 1, org_code: "PSG", org_name: "ProSportsGear PH", title: "Quarantine batch #42 review", category: "data_quality", status: "open", created_by_name: "Super Admin", message_count: 2, updated_at: new Date().toISOString() },
        ],
        requests: [
          { request_id: 1, org_code: "KPOP", org_name: "KpopHAVEN PH", title: "Q4 Pre-order release dates", request_type: "new_field", status: "requested", requested_by_name: "Executive", due_date: null, created_at: new Date().toISOString(), description: "Include album release date in contract v1.4 payload." },
        ],
        docs: [],
        error: null,
      });
      return;
    }
    try {
      const [threads, requests, docs] = await Promise.all([
        apiSelect("v_collab_threads", { order: "updated_at", ascending: false, limit: 100 }),
        apiSelect("v_data_requests", { order: "created_at", ascending: false, limit: 100 }),
        apiSelect("v_shared_documents", { order: "created_at", ascending: false, limit: 100 }),
      ]);
      setState({ status: "ready", threads: threads || [], requests: requests || [], docs: docs || [], error: null });
    } catch (err) {
      setState({ status: "error", threads: [], requests: [], docs: [], error: explainApiError(err, "Collaboration") });
    }
  }, [source]);

  useEffect(() => {
    load();
  }, [load]);

  async function openThread(t) {
    setActiveThread(t);
    if (source === "demo") {
      setMessages([
        { message_id: 1, author_name: "Super Admin", author_role: "super_admin", body: "Please check the withheld order lines from Dec 15.", created_at: new Date().toISOString() },
      ]);
      return;
    }
    try {
      const rows = await apiSelect("v_collab_messages", {
        filters: [{ op: "eq", col: "thread_id", val: t.thread_id }],
        order: "created_at",
        ascending: true,
        limit: 200,
      });
      setMessages(rows || []);
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Thread messages")?.text || "Could not load messages." });
    }
  }

  async function handleCreateThread(e) {
    e.preventDefault();
    setBusy(true);
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setFeedback({ tone: "good", text: "Thread created (demo)." });
      } else {
        await apiRpc("create_collab_thread", {
          p_org_code: isStoreUser ? orgCode : newThread.org_code,
          p_title: newThread.title,
          p_category: newThread.category,
          p_body: newThread.body,
        });
        setNewThread((s) => ({ ...s, title: "", body: "" }));
        setFeedback({ tone: "good", text: "Thread created." });
        await load();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Create thread")?.text || "Could not create thread." });
    } finally {
      setBusy(false);
    }
  }

  async function handleReply(e) {
    e.preventDefault();
    if (!activeThread || !replyText.trim()) return;
    setBusy(true);
    try {
      if (source !== "demo") {
        await apiRpc("post_collab_message", { p_thread_id: activeThread.thread_id, p_body: replyText });
        setReplyText("");
        await openThread(activeThread);
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Post reply")?.text || "Could not send message." });
    } finally {
      setBusy(false);
    }
  }

  async function handleCreateRequest(e) {
    e.preventDefault();
    setBusy(true);
    setFeedback({ tone: "", text: "" });
    try {
      if (source !== "demo") {
        await apiRpc("create_data_request", {
          p_org_code: isStoreUser ? orgCode : newReq.org_code,
          p_title: newReq.title,
          p_description: newReq.description,
          p_request_type: newReq.request_type,
          p_due_date: newReq.due_date || null,
        });
        setNewReq((s) => ({ ...s, title: "", description: "", due_date: "" }));
        setFeedback({ tone: "good", text: "Data request submitted." });
        await load();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Data request")?.text || "Could not submit request." });
    } finally {
      setBusy(false);
    }
  }

  async function updateRequestStatus(requestId, status) {
    setBusy(true);
    try {
      if (source !== "demo") {
        await apiRpc("update_data_request_status", { p_request_id: requestId, p_status: status });
        setFeedback({ tone: "good", text: `Request marked ${status}.` });
        await load();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Update request")?.text || "Update failed." });
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <PageHeader
        title="Collaboration & Data Requests"
        subtitle="Secure parent-store threads, private shared documents, and tracked data requests"
      />
      <DataSourceBar source={source} setSource={setSource} note="Scoped per organization via database RLS" />
      {source === "demo" ? <DemoBanner actionNote="messages and requests are simulated locally" /> : null}

      {feedback.text ? <div className={`card feedback ${feedback.tone}`} role="status">{feedback.text}</div> : null}

      <div className="olap-tabs" role="tablist">
        <button type="button" role="tab" aria-selected={tab === "threads"} className={tab === "threads" ? "on" : ""} onClick={() => setTab("threads")}>
          Threads ({state.threads.length})
        </button>
        <button type="button" role="tab" aria-selected={tab === "requests"} className={tab === "requests" ? "on" : ""} onClick={() => setTab("requests")}>
          Data Requests ({state.requests.length})
        </button>
      </div>

      {state.status === "loading" ? <p className="muted">Loading collaboration…</p> : null}
      {state.status === "error" ? (
        state.error?.kind === "missing" ? <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} /> :
        <section className="card"><p className="error">{state.error?.text || "Could not load collaboration."}</p></section>
      ) : null}

      {state.status === "ready" && tab === "threads" ? (
        <div className="grid-2" style={{ alignItems: "start" }}>
          <section className="card">
            <div className="section-head">
              <h2 className="olap-row" style={{ gap: "8px" }}><MessageSquare size={16} aria-hidden="true" /> Active Threads</h2>
            </div>
            <div className="scroll">
              <table>
                <thead>
                  <tr><th>Org</th><th>Topic</th><th>Status</th><th>Msgs</th></tr>
                </thead>
                <tbody>
                  {state.threads.map((t) => (
                    <tr key={t.thread_id} onClick={() => openThread(t)} style={{ cursor: "pointer" }}>
                      <td><strong>{t.org_code}</strong></td>
                      <td>
                        <div><strong>{t.title}</strong></div>
                        <div className="muted small">{t.category} · {dateTimeLabel(t.updated_at)}</div>
                      </td>
                      <td><StatusBadge value={t.status === "open" ? "active" : "ok"} label={t.status} /></td>
                      <td>{t.message_count}</td>
                    </tr>
                  ))}
                  {!state.threads.length ? <tr><td colSpan={4} className="muted">No threads yet.</td></tr> : null}
                </tbody>
              </table>
            </div>

            <form onSubmit={handleCreateThread} className="mt-4">
              <h3>Start a Thread</h3>
              <div className="olap-row mt-2" style={{ gap: "8px", flexWrap: "wrap" }}>
                {!isStoreUser ? (
                  <select value={newThread.org_code} onChange={(e) => setNewThread((s) => ({ ...s, org_code: e.target.value }))}>
                    <option value="PSG">PSG</option><option value="KPOP">KPOP</option><option value="ZPU">ZPU</option>
                  </select>
                ) : null}
                <select value={newThread.category} onChange={(e) => setNewThread((s) => ({ ...s, category: e.target.value }))}>
                  <option value="general">General</option>
                  <option value="data_quality">Data Quality</option>
                  <option value="operations">Operations</option>
                  <option value="compliance">Compliance</option>
                </select>
                <input type="text" placeholder="Thread title" value={newThread.title} onChange={(e) => setNewThread((s) => ({ ...s, title: e.target.value }))} required style={{ flex: 1, minWidth: "180px" }} />
              </div>
              <textarea rows={3} placeholder="Write the opening message…" value={newThread.body} onChange={(e) => setNewThread((s) => ({ ...s, body: e.target.value }))} required className="mt-2" style={{ width: "100%" }} />
              <button type="submit" className="btn btn-primary mt-2" disabled={busy}>Create Thread</button>
            </form>
          </section>

          <section className="card">
            <div className="section-head">
              <h2>{activeThread ? `${activeThread.org_code}: ${activeThread.title}` : "Select a thread"}</h2>
            </div>
            {activeThread ? (
              <>
                <div style={{ maxHeight: "320px", overflowY: "auto", display: "grid", gap: "10px" }}>
                  {messages.map((m) => (
                    <div key={m.message_id} className="card" style={{ padding: "10px" }}>
                      <div className="muted small"><strong>{m.author_name || m.author_role || "User"}</strong> · {dateTimeLabel(m.created_at)}</div>
                      <div className="mt-1">{m.body}</div>
                    </div>
                  ))}
                </div>
                <form onSubmit={handleReply} className="olap-row mt-3" style={{ gap: "8px" }}>
                  <input type="text" placeholder="Write a reply…" value={replyText} onChange={(e) => setReplyText(e.target.value)} style={{ flex: 1 }} required />
                  <button type="submit" className="btn btn-primary" disabled={busy}><Send size={14} aria-hidden="true" /> Send</button>
                </form>
              </>
            ) : (
              <p className="muted">Click any thread on the left to read and reply.</p>
            )}
          </section>
        </div>
      ) : null}

      {state.status === "ready" && tab === "requests" ? (
        <section className="card">
          <div className="section-head"><h2 className="olap-row" style={{ gap: "8px" }}><FileUp size={16} aria-hidden="true" /> Data Requests</h2></div>
          <div className="scroll">
            <table>
              <thead>
                <tr><th>Org</th><th>Request</th><th>Type</th><th>Status</th><th>Due</th><th>Actions</th></tr>
              </thead>
              <tbody>
                {state.requests.map((r) => (
                  <tr key={r.request_id}>
                    <td><strong>{r.org_code}</strong></td>
                    <td>
                      <div><strong>{r.title}</strong></div>
                      <div className="muted small">{r.description}</div>
                    </td>
                    <td><code>{r.request_type}</code></td>
                    <td><StatusBadge value={r.status === "fulfilled" || r.status === "approved" ? "ok" : r.status === "rejected" ? "error" : "warning"} label={r.status} /></td>
                    <td>{r.due_date || "–"}</td>
                    <td>
                      <div className="olap-row" style={{ gap: "6px" }}>
                        {canApproveReq && r.status === "requested" ? (
                          <button type="button" className="btn btn-primary" disabled={busy} onClick={() => updateRequestStatus(r.request_id, "approved")}>Approve</button>
                        ) : null}
                        {r.status === "approved" || r.status === "in_progress" ? (
                          <button type="button" className="btn btn-secondary" disabled={busy} onClick={() => updateRequestStatus(r.request_id, "fulfilled")}>Mark Fulfilled</button>
                        ) : null}
                      </div>
                    </td>
                  </tr>
                ))}
                {!state.requests.length ? <tr><td colSpan={6} className="muted">No data requests yet.</td></tr> : null}
              </tbody>
            </table>
          </div>

          <form onSubmit={handleCreateRequest} className="mt-4">
            <h3>New Data Request</h3>
            <div className="olap-row mt-2" style={{ gap: "8px", flexWrap: "wrap" }}>
              {!isStoreUser ? (
                <select value={newReq.org_code} onChange={(e) => setNewReq((s) => ({ ...s, org_code: e.target.value }))}>
                  <option value="PSG">PSG</option><option value="KPOP">KPOP</option><option value="ZPU">ZPU</option>
                </select>
              ) : null}
              <select value={newReq.request_type} onChange={(e) => setNewReq((s) => ({ ...s, request_type: e.target.value }))}>
                <option value="backfill">Backfill</option>
                <option value="correction">Correction</option>
                <option value="new_field">New Field (v1.4)</option>
                <option value="document">Document</option>
                <option value="other">Other</option>
              </select>
              <input type="text" placeholder="Request title" value={newReq.title} onChange={(e) => setNewReq((s) => ({ ...s, title: e.target.value }))} required style={{ flex: 1, minWidth: "200px" }} />
              <input type="date" aria-label="Due date" value={newReq.due_date} onChange={(e) => setNewReq((s) => ({ ...s, due_date: e.target.value }))} />
            </div>
            <textarea rows={2} placeholder="Describe what data is needed and why…" value={newReq.description} onChange={(e) => setNewReq((s) => ({ ...s, description: e.target.value }))} required className="mt-2" style={{ width: "100%" }} />
            <button type="submit" className="btn btn-primary mt-2" disabled={busy}>Submit Request</button>
          </form>
        </section>
      ) : null}
    </>
  );
}
