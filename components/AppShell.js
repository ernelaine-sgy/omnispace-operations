"use client";

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect, useRef } from "react";
import { ChevronRight, Hourglass, LogOut, ShieldAlert } from "lucide-react";
import { useAuth } from "../lib/auth";
import { APP_NAME, APP_TAGLINE, HOME_PATH, ROLE_LABELS, homeFor, navFor, navItemForPath } from "../lib/config";
import NavIcon from "./NavIcon";

const initials = (name) =>
  (name || "?")
    .replace(/@.*/, "")
    .split(/[\s._-]+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((w) => w[0].toUpperCase())
    .join("") || "?";

function Brand({ href = HOME_PATH }) {
  return (
    <Link href={href} className="brand" aria-label={`${APP_NAME} ${APP_TAGLINE} home`}>
      {/* The official OmniSpace logo from the owner's portal design: dark lettering for light mode, light for dark. */}
      <img src="/omnispace-official.svg" alt="" className="brand-logo brand-logo-light" width={144} height={128} />
      <img src="/omnispace-official-light.svg" alt="" className="brand-logo brand-logo-dark" width={144} height={128} />
    </Link>
  );
}

function Notice({ icon: Icon, title, children }) {
  return (
    <section className="card notice" role="status">
      <Icon size={22} strokeWidth={1.8} aria-hidden="true" />
      <div>
        <h2>{title}</h2>
        <div className="muted">{children}</div>
      </div>
    </section>
  );
}

// Wraps every signed-in page: redirects to /login when signed out, renders the role-based sidebar,
// and refuses pages the user's role may not open. The database still enforces every permission itself.
export default function AppShell({ children }) {
  const { session, loading, role, isActive, isDemoAuth, profileError, user, displayName, signOut } = useAuth();
  const router = useRouter();
  const pathname = usePathname();
  const activeRef = useRef(null);

  useEffect(() => {
    if (!loading && !session) router.replace("/login");
  }, [loading, session, router]);

  // Someone sent to the other role's landing page (the root redirect, an old link) goes to their own instead.
  useEffect(() => {
    if (loading || !role) return;
    const item = navItemForPath(pathname);
    if (item && !item.roles.includes(role) && item.href === HOME_PATH) router.replace(homeFor(role));
  }, [loading, role, pathname, router]);

  // On narrow screens the menu scrolls sideways; keep the current page's item in view.
  useEffect(() => {
    activeRef.current?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }, [pathname, loading]);

  if (loading || !session) return <p className="muted center">Loading…</p>;

  const items = navFor(role);
  const current = navItemForPath(pathname);
  const allowed = Boolean(role) && (!current || current.roles.includes(role));

  let content = children;
  if (profileError) {
    content = (
      <Notice icon={ShieldAlert} title="Access level unavailable">
        <p>{profileError}</p>
        <p>Nothing is shown until your access level can be confirmed.</p>
      </Notice>
    );
  } else if (!isActive) {
    content = (
      <Notice icon={Hourglass} title="Your account is awaiting approval">
        <p>A Super Admin must activate your account before you can use {APP_NAME}.</p>
      </Notice>
    );
  } else if (!allowed) {
    content = (
      <Notice icon={ShieldAlert} title="You don't have access to this page">
        <p>
          This page is available to {current?.roles.includes("super_admin") ? "Super Admins" : "Executives"} only.
        </p>
      </Notice>
    );
  }

  return (
    <div className="shell">
      <aside className="side" aria-label="Main navigation">
        <Brand href={homeFor(role)} />
        <nav className="side-nav">
          {items.map((item, i) => {
            const active = current?.href === item.href;
            const groupLabel = item.group && item.group !== items[i - 1]?.group ? item.group : null;
            return [
              groupLabel ? (
                <span key={`g-${groupLabel}`} className="side-group" role="presentation">
                  {groupLabel}
                </span>
              ) : null,
              <Link
                key={item.href}
                href={item.href}
                ref={active ? activeRef : undefined}
                className={active ? "active" : undefined}
                aria-current={active ? "page" : undefined}
              >
                <NavIcon name={item.icon} />
                <span>{item.label}</span>
              </Link>,
            ];
          })}
        </nav>
        <div className="side-user">
          <span className="avatar" aria-hidden="true">
            {initials(displayName || user?.email)}
          </span>
          <span className="side-user-text">
            <span className="side-user-name truncate" title={user?.email || ""}>
              {displayName}
            </span>
            <span className="side-user-role">
              {role ? ROLE_LABELS[role] || role : "No access yet"}
              {isDemoAuth ? " (Demo)" : ""}
            </span>
          </span>
          <button type="button" className="icon-btn" onClick={signOut} aria-label="Sign out" title="Sign out">
            <LogOut size={18} strokeWidth={1.8} aria-hidden="true" />
          </button>
        </div>
      </aside>
      <div className="workspace">
        <header className="topbar">
          <nav className="breadcrumbs" aria-label="Breadcrumb">
            <span>{current?.group || "Workspace"}</span>
            <ChevronRight size={14} aria-hidden="true" />
            <strong aria-current="page">{current?.label || APP_NAME}</strong>
          </nav>
          <div className="topbar-profile">
            <span className="avatar" aria-hidden="true">
              {initials(displayName || user?.email)}
            </span>
            <span className="topbar-user">
              <strong className="truncate" title={user?.email || ""}>
                {displayName}
              </strong>
              <small>
                {role ? ROLE_LABELS[role] || role : "No access yet"}
                {isDemoAuth ? " (Demo)" : ""}
              </small>
            </span>
          </div>
        </header>
        <main className="page">{content}</main>
      </div>
    </div>
  );
}
