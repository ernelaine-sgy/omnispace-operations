"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import PageHeader from "./PageHeader";
import {
  DataSourceBar,
  DemoBanner,
  MfaNotice,
  MissingSourceNotice,
  StatusBadge,
} from "./DataSourceBar";
import { useAuth } from "../lib/auth";
import { getSupabase } from "../lib/supabase";
import { ROLE_LABELS, ROLES } from "../lib/config";
import { apiRpc, explainApiError, manilaToday } from "../lib/platform";
import { createDemoStore } from "../lib/platformDemo";
import { dateTimeLabel } from "../lib/format";

export default function UsersScreen() {
  const { userId, aal } = useAuth();
  const today = useMemo(() => manilaToday(), []);
  const [source, setSource] = useState("warehouse");
  const [demoStore, setDemoStore] = useState(() => createDemoStore(today));
  const [state, setState] = useState({ status: "loading", users: [], error: null });
  const [search, setSearch] = useState("");
  const [roleFilter, setRoleFilter] = useState("ALL");
  const [statusFilter, setStatusFilter] = useState("ALL");
  const [busyId, setBusyId] = useState("");
  const [feedback, setFeedback] = useState({ tone: "", text: "" });
  const [newUser, setNewUser] = useState({ email: "", full_name: "", password: "", role: ROLES.EXECUTIVE, is_active: true });
  const [creating, setCreating] = useState(false);

  const loadUsers = useCallback(async () => {
    setState((prev) => ({ ...prev, status: "loading", error: null }));
    if (source === "demo") {
      setState({ status: "ready", users: demoStore.users, error: null });
      return;
    }
    try {
      let rows;
      try {
        rows = await apiRpc("admin_list_account_monitoring");
      } catch {
        rows = await apiRpc("list_users");
      }
      setState({ status: "ready", users: rows || [], error: null });
    } catch (err) {
      setState({ status: "error", users: [], error: explainApiError(err, "User Management") });
    }
  }, [source, demoStore.users]);

  useEffect(() => {
    loadUsers();
  }, [loadUsers]);

  async function toggleActive(targetUser) {
    setBusyId(targetUser.id);
    setFeedback({ tone: "", text: "" });
    const next = !targetUser.is_active;
    try {
      if (source === "demo") {
        setDemoStore((prev) => ({
          ...prev,
          users: prev.users.map((u) => (u.id === targetUser.id ? { ...u, is_active: next } : u)),
        }));
        setFeedback({ tone: "good", text: `${targetUser.email} ${next ? "activated" : "deactivated"} (demo).` });
      } else {
        await apiRpc("admin_set_user_active", { p_user: targetUser.id, p_active: next });
        setFeedback({ tone: "good", text: `${targetUser.email} ${next ? "activated" : "deactivated"}.` });
        await loadUsers();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "User activation")?.text || "Update failed." });
    } finally {
      setBusyId("");
    }
  }

  async function changeRole(targetUser, nextRole) {
    if (nextRole === targetUser.role) return;
    setBusyId(targetUser.id);
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setDemoStore((prev) => ({
          ...prev,
          users: prev.users.map((u) => (u.id === targetUser.id ? { ...u, role: nextRole } : u)),
        }));
        setFeedback({ tone: "good", text: `${targetUser.email} updated to ${ROLE_LABELS[nextRole]} (demo).` });
      } else {
        await apiRpc("admin_set_user_role", {
          p_user: targetUser.id,
          p_role: nextRole,
          p_org_code: null,
        });
        setFeedback({ tone: "good", text: `${targetUser.email} updated to ${ROLE_LABELS[nextRole]}.` });
        await loadUsers();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: explainApiError(err, "Role change")?.text || "Role update failed." });
    } finally {
      setBusyId("");
    }
  }

  async function resetPassword(targetUser) {
    const nextPassword = window.prompt(`Enter a new password for ${targetUser.email} (min 8 characters):`);
    if (nextPassword === null) return;
    if (nextPassword.length < 8) {
      setFeedback({ tone: "bad", text: "Password must be at least 8 characters." });
      return;
    }
    setBusyId(targetUser.id);
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setFeedback({ tone: "good", text: `Password reset for ${targetUser.email} (demo).` });
      } else {
        const { data: sess } = await getSupabase().auth.getSession();
        const token = sess?.session?.access_token;
        const res = await fetch("/api/admin/users", {
          method: "PATCH",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({ userId: targetUser.id, password: nextPassword }),
        });
        const json = await res.json();
        if (!res.ok) throw new Error(json?.error || "Could not reset password.");
        setFeedback({ tone: "good", text: `Password updated for ${targetUser.email}.` });
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: err?.message || "Could not reset password." });
    } finally {
      setBusyId("");
    }
  }

  async function handleCreateUser(e) {
    e.preventDefault();
    setCreating(true);
    setFeedback({ tone: "", text: "" });
    try {
      if (source === "demo") {
        setDemoStore((prev) => ({
          ...prev,
          users: [
            ...prev.users,
            {
              id: `demo-${Date.now()}`,
              email: newUser.email,
              full_name: newUser.full_name,
              role: newUser.role,
              is_active: newUser.is_active,
              created_at: new Date().toISOString(),
            },
          ],
        }));
        setNewUser({ email: "", full_name: "", password: "", role: ROLES.EXECUTIVE, is_active: true });
        setFeedback({ tone: "good", text: "User added (demo)." });
      } else {
        const { data: sess } = await getSupabase().auth.getSession();
        const token = sess?.session?.access_token;
        const res = await fetch("/api/admin/users", {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify(newUser),
        });
        const json = await res.json();
        if (!res.ok) throw new Error(json?.error || "Could not create user.");
        setNewUser({ email: "", full_name: "", password: "", role: ROLES.EXECUTIVE, is_active: true });
        setFeedback({ tone: "good", text: `User ${json.email} created and ready.` });
        await loadUsers();
      }
    } catch (err) {
      setFeedback({ tone: "bad", text: err?.message || "Could not create user." });
    } finally {
      setCreating(false);
    }
  }

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return state.users.filter((u) => {
      if (roleFilter !== "ALL" && u.role !== roleFilter) return false;
      if (statusFilter === "active" && !u.is_active) return false;
      if (statusFilter === "inactive" && u.is_active) return false;
      if (!q) return true;
      return (
        String(u.email || "").toLowerCase().includes(q) ||
        String(u.full_name || "").toLowerCase().includes(q)
      );
    });
  }, [state.users, search, roleFilter, statusFilter]);

  return (
    <>
      <PageHeader
        title="User Management"
        subtitle="Account activation and role assignments (Super Admin only; changes are audited)"
      />

      <DataSourceBar
        source={source}
        setSource={setSource}
        note="New signups start inactive until approved · Self-modification blocked"
      />
      {source === "demo" ? <DemoBanner actionNote="user changes stay in your browser" /> : null}
      <MfaNotice aal={aal} source={source} />

      {feedback.text ? (
        <div className={`card feedback ${feedback.tone}`} role="status">
          {feedback.text}
        </div>
      ) : null}

      <section className="card mb-4">
        <div className="section-head">
          <h2>Add User</h2>
          <span className="muted small">Create an Executive or Super Admin account</span>
        </div>
        <form onSubmit={handleCreateUser} className="olap-row" style={{ gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
          <input
            type="email"
            placeholder="Email address"
            value={newUser.email}
            onChange={(e) => setNewUser((s) => ({ ...s, email: e.target.value }))}
            required
            style={{ minWidth: "200px" }}
          />
          <input
            type="text"
            placeholder="Full name (optional)"
            value={newUser.full_name}
            onChange={(e) => setNewUser((s) => ({ ...s, full_name: e.target.value }))}
            style={{ minWidth: "160px" }}
          />
          <input
            type="password"
            placeholder="Password (8+ chars)"
            value={newUser.password}
            onChange={(e) => setNewUser((s) => ({ ...s, password: e.target.value }))}
            required
            minLength={8}
            style={{ minWidth: "150px" }}
          />
          <select value={newUser.role} onChange={(e) => setNewUser((s) => ({ ...s, role: e.target.value }))} aria-label="New user role">
            <option value={ROLES.EXECUTIVE}>Executive</option>
            <option value={ROLES.SUPER_ADMIN}>Super Admin</option>
          </select>
          <label className="olap-inline small">
            <input type="checkbox" checked={newUser.is_active} onChange={(e) => setNewUser((s) => ({ ...s, is_active: e.target.checked }))} />
            Active immediately
          </label>
          <button type="submit" className="btn btn-primary" disabled={creating}>
            {creating ? "Creating…" : "Add User"}
          </button>
        </form>
      </section>

      <div className="olap-toolbar">
        <input
          type="search"
          placeholder="Search email or name…"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          aria-label="Search users"
        />
        <label className="olap-inline small">
          Role
          <select value={roleFilter} onChange={(e) => setRoleFilter(e.target.value)}>
            <option value="ALL">All roles</option>
            <option value={ROLES.EXECUTIVE}>Executive</option>
            <option value={ROLES.SUPER_ADMIN}>Super Admin</option>
          </select>
        </label>
        <label className="olap-inline small">
          Status
          <select value={statusFilter} onChange={(e) => setStatusFilter(e.target.value)}>
            <option value="ALL">All</option>
            <option value="active">Active</option>
            <option value="inactive">Inactive</option>
          </select>
        </label>
      </div>

      {state.status === "loading" ? <p className="muted">Loading users…</p> : null}

      {state.status === "error" ? (
        state.error?.kind === "missing" ? (
          <MissingSourceNotice message={state.error.text} onUseDemo={() => setSource("demo")} />
        ) : (
          <section className="card">
            <p className="error">{state.error?.text || "Could not load users."}</p>
          </section>
        )
      ) : null}

      {state.status === "ready" ? (
        <section className="card">
          <div className="section-head">
            <h2>Accounts ({filtered.length})</h2>
          </div>
          <div className="scroll">
            <table>
              <thead>
                <tr>
                  <th>User</th>
                  <th>Status</th>
                  <th>Role</th>
                  <th>MFA</th>
                  <th>30d Activity</th>
                  <th>Last Sign In</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {filtered.map((u) => {
                  const isSelf = source === "warehouse" && userId && u.id === userId;
                  return (
                    <tr key={u.id}>
                      <td>
                        <div><strong>{u.full_name || u.email}</strong></div>
                        <div className="muted small">{u.email}</div>
                      </td>
                      <td>
                        <StatusBadge value={u.is_active ? "active" : "inactive"} label={u.is_active ? "Active" : "Inactive"} />
                      </td>
                      <td>
                        <select
                          aria-label={`Role for ${u.email}`}
                          value={u.role || ROLES.EXECUTIVE}
                          disabled={isSelf || busyId === u.id}
                          onChange={(e) => changeRole(u, e.target.value)}
                        >
                          <option value={ROLES.EXECUTIVE}>Executive</option>
                          <option value={ROLES.SUPER_ADMIN}>Super Admin</option>
                        </select>
                      </td>
                      <td>
                        {u.mfa_enrolled == null ? (
                          <span className="muted small">–</span>
                        ) : (
                          <StatusBadge value={u.mfa_enrolled ? "active" : "warning"} label={u.mfa_enrolled ? "TOTP On" : "No MFA"} />
                        )}
                      </td>
                      <td>{u.recent_audit_count != null ? `${u.recent_audit_count} events` : "–"}</td>
                      <td>{dateTimeLabel(u.last_sign_in_at)}</td>
                      <td>
                        {isSelf ? (
                          <span className="muted small">Current session (cannot self-modify)</span>
                        ) : (
                          <div className="olap-row" style={{ gap: "6px" }}>
                            <button
                              type="button"
                              className={u.is_active ? "ghost olap-small-btn" : "olap-small-btn"}
                              disabled={busyId === u.id}
                              onClick={() => toggleActive(u)}
                            >
                              {u.is_active ? "Deactivate" : "Activate"}
                            </button>
                            <button
                              type="button"
                              className="ghost olap-small-btn"
                              disabled={busyId === u.id}
                              onClick={() => resetPassword(u)}
                            >
                              Reset password
                            </button>
                          </div>
                        )}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </section>
      ) : null}
    </>
  );
}
