"use client";

// Notification Center (your brief): the bell in the top bar. Shows the signed-in person's own notifications (row-level
// security: nobody reads anyone else's), with an unread count, and marks them read. It checks again every minute and
// whenever the window comes back into focus. Links only ever lead to pages inside OmniSpace.

import Link from "next/link";
import { useCallback, useEffect, useRef, useState } from "react";
import { Bell } from "lucide-react";
import { apiRpc, apiSelect } from "../lib/platform";
import { SEVERITY_TONE, safeLink, unreadCount } from "../lib/decision.js";
import { dateTimeLabel } from "../lib/format";

export default function NotificationBell() {
  const [rows, setRows] = useState(null);
  const [open, setOpen] = useState(false);
  const [available, setAvailable] = useState(true);
  const ref = useRef(null);

  const load = useCallback(async () => {
    try {
      setRows(await apiSelect("v_my_notifications", { order: "created_at", ascending: false, limit: 30 }));
      setAvailable(true);
    } catch {
      // The notification view is not on this database yet (migration 42): hide the bell rather than show an error.
      setAvailable(false);
    }
  }, []);

  useEffect(() => {
    load();
    const t = setInterval(load, 60000);
    const focus = () => load();
    window.addEventListener("focus", focus);
    return () => {
      clearInterval(t);
      window.removeEventListener("focus", focus);
    };
  }, [load]);

  useEffect(() => {
    const close = (e) => !ref.current?.contains(e.target) && setOpen(false);
    const esc = (e) => e.key === "Escape" && setOpen(false);
    window.addEventListener("mousedown", close);
    window.addEventListener("keydown", esc);
    return () => {
      window.removeEventListener("mousedown", close);
      window.removeEventListener("keydown", esc);
    };
  }, []);

  if (!available) return null;
  const unread = unreadCount(rows);

  async function markRead(ids = null) {
    try {
      await apiRpc("notifications_mark_read", { p_ids: ids });
      await load();
    } catch {
      /* the list stays as it is; the next refresh shows the real state */
    }
  }

  return (
    <div ref={ref} className="profile-area">
      <button
        type="button"
        className={`icon-btn notification-btn ${unread ? "has-alert" : ""}`}
        aria-label={unread ? `Notifications, ${unread} unread` : "Notifications"}
        aria-expanded={open}
        onClick={() => setOpen(!open)}
      >
        <Bell size={18} aria-hidden="true" />
        {unread ? <span className="notif-count">{unread > 9 ? "9+" : unread}</span> : null}
      </button>
      {open ? (
        <div className="notifications" role="dialog" aria-label="Notifications">
          <div className="popover-head">
            <strong>Notifications</strong>
            {unread ? (
              <button type="button" className="btn btn-ghost" onClick={() => markRead(null)}>
                Mark all read
              </button>
            ) : null}
          </div>
          {rows?.length ? (
            <ul className="notif-list">
              {rows.map((n) => {
                const link = safeLink(n.link);
                const body = (
                  <>
                    <span className={`notif-dot tone-${SEVERITY_TONE[n.severity] || "neutral"}`} aria-hidden="true" />
                    <span>
                      <strong>{n.title}</strong>
                      {n.body ? <small>{n.body}</small> : null}
                      <small className="muted">{dateTimeLabel(n.created_at)}</small>
                    </span>
                  </>
                );
                return (
                  <li key={n.notification_id} className={n.read_at ? "read" : "unread"}>
                    {link ? (
                      <Link
                        href={link}
                        onClick={() => {
                          setOpen(false);
                          if (!n.read_at) markRead([n.notification_id]);
                        }}
                      >
                        {body}
                      </Link>
                    ) : (
                      <button type="button" onClick={() => !n.read_at && markRead([n.notification_id])}>
                        {body}
                      </button>
                    )}
                  </li>
                );
              })}
            </ul>
          ) : (
            <p className="muted small">Nothing new. Insights and actions that involve you will show here.</p>
          )}
          <div className="popover-foot">
            <Link href="/action-center" onClick={() => setOpen(false)}>
              Open the Action Center
            </Link>
          </div>
        </div>
      ) : null}
    </div>
  );
}
