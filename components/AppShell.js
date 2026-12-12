"use client";

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect } from "react";
import { useAuth } from "../lib/auth";
import { APP_NAME, NAV, ORGS } from "../lib/config";

// Wraps every signed-in page: redirects to /login when signed out,
// and renders the sidebar and top bar.
export default function AppShell({ children }) {
  const { session, loading, org, user, signOut } = useAuth();
  const router = useRouter();
  const pathname = usePathname();

  useEffect(() => {
    if (!loading && !session) router.replace("/login");
  }, [loading, session, router]);

  if (loading || !session) return <p className="muted center">Loading…</p>;

  return (
    <div className="shell">
      <aside className="side">
        <div className="brand">{APP_NAME}</div>
        <nav>
          {NAV.map((item) => (
            <Link
              key={item.href}
              href={item.href}
              className={pathname === item.href ? "active" : ""}
            >
              {item.label}
              {item.ready ? null : <span className="soon">soon</span>}
            </Link>
          ))}
        </nav>
        <div className="who">
          <div className="muted small">{org ? ORGS[org].name : "No organization"}</div>
          <div className="small truncate">{user?.email}</div>
          <button className="ghost" onClick={signOut}>
            Sign out
          </button>
        </div>
      </aside>
      <main className="page">
        {org ? (
          children
        ) : (
          <p className="error">
            This account is not linked to an organization. Ask an admin to set app_metadata.org on your user.
          </p>
        )}
      </main>
    </div>
  );
}
