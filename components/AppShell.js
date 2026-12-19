"use client";

// The signed-in frame, laid out like the owner's OmniSpace Operations Portal design: a white sidebar with the logo,
// collapsible sections and the account at the foot; a top bar with the sidebar toggle, breadcrumbs, a module finder,
// the light/dark switch and the profile menu. It also redirects to /login when signed out and refuses pages the
// role may not open. The database still enforces every permission itself.

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { ChevronRight, Hourglass, LogOut, Menu, Moon, PanelLeft, Search, Settings as SettingsIcon, ShieldAlert, Sun, X } from "lucide-react";
import { useAuth } from "../lib/auth";
import { APP_NAME, APP_TAGLINE, HOME_PATH, ROLE_LABELS, homeFor, navFor, navGroupsFor, navItemForPath } from "../lib/config";
import NavIcon from "./NavIcon";
import NotificationBell from "./NotificationBell";

const initials = (name) =>
  (name || "?")
    .replace(/@.*/, "")
    .split(/[\s._-]+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((w) => w[0].toUpperCase())
    .join("") || "?";

function useStored(key, initial) {
  const [value, setValue] = useState(initial);
  useEffect(() => {
    try {
      const v = localStorage.getItem(key);
      if (v != null) setValue(JSON.parse(v));
    } catch {
      /* storage unavailable */
    }
  }, [key]);
  const save = (next) => {
    setValue(next);
    try {
      localStorage.setItem(key, JSON.stringify(next));
    } catch {
      /* storage unavailable */
    }
  };
  return [value, save];
}

// The official logo: dark lettering on the light theme, white lettering on the dark theme, the symbol alone in the
// collapsed rail. omnispace-official-light.svg is the version for light backgrounds.
export function Brand({ href = HOME_PATH, compact = false }) {
  return (
    <Link href={href} className={`brand ${compact ? "brand-compact" : ""}`} aria-label={`${APP_NAME} ${APP_TAGLINE} home`}>
      {compact ? (
        <img src="/omnispace-official-light.svg#symbol-only" alt="" />
      ) : (
        <>
          <img className="brand-light" src="/omnispace-official-light.svg" alt="" />
          <img className="brand-dark" src="/omnispace-official.svg" alt="" />
        </>
      )}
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

function ModuleFinder({ items, onClose }) {
  const dialog = useRef(null);
  const [query, setQuery] = useState("");
  useEffect(() => {
    const node = dialog.current;
    node?.showModal();
    return () => node?.close();
  }, []);
  const q = query.trim().toLowerCase();
  const results = items.filter((i) => i.label.toLowerCase().includes(q));
  return (
    <dialog
      ref={dialog}
      className="modal"
      aria-label="Find a module"
      onCancel={(e) => {
        e.preventDefault();
        onClose();
      }}
    >
      <div className="modal-head">
        <h2>Find a module</h2>
        <button type="button" className="icon-btn" aria-label="Close dialog" onClick={onClose}>
          <X size={18} aria-hidden="true" />
        </button>
      </div>
      <label className="search">
        <Search size={17} aria-hidden="true" />
        <span className="sr-only">Search modules</span>
        <input autoFocus type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Search modules…" />
      </label>
      <nav className="module-results" aria-label="Module results">
        {results.map((i) => (
          <Link key={i.href} href={i.href} className="btn btn-ghost" onClick={onClose}>
            <NavIcon name={i.icon} size={16} />
            <span>{i.label}</span>
          </Link>
        ))}
      </nav>
      {!results.length ? <p className="empty">No matching modules. Try a different name.</p> : null}
    </dialog>
  );
}

export default function AppShell({ children }) {
  const { session, loading, role, orgCode, aal, isActive, isDemoAuth, profileError, user, displayName, signOut } = useAuth();
  const router = useRouter();
  const pathname = usePathname();
  const [collapsed, setCollapsed] = useStored("omni-sidebar-collapsed", false);
  const [theme, setTheme] = useState("light");
  const [closedGroups, setClosedGroups] = useState([]);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [narrow, setNarrow] = useState(false);
  const [profileOpen, setProfileOpen] = useState(false);
  const [finderOpen, setFinderOpen] = useState(false);
  const profileRef = useRef(null);

  useEffect(() => {
    if (!loading && !session) router.replace("/login");
  }, [loading, session, router]);

  // Someone sent to the other role's landing page (the root redirect, an old link) goes to their own instead.
  useEffect(() => {
    if (loading || !role) return;
    const item = navItemForPath(pathname);
    if (item && !item.roles.includes(role) && item.href === HOME_PATH) router.replace(homeFor(role));
  }, [loading, role, pathname, router]);

  useEffect(() => {
    setTheme(document.documentElement.dataset.theme === "dark" ? "dark" : "light");
    const screen = window.matchMedia("(max-width: 899px)");
    const update = () => {
      setNarrow(screen.matches);
      if (!screen.matches) setMobileOpen(false);
    };
    update();
    screen.addEventListener("change", update);
    return () => screen.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    setMobileOpen(false);
    setProfileOpen(false);
  }, [pathname]);

  useEffect(() => {
    const onKey = (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setFinderOpen((v) => !v);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  useEffect(() => {
    const close = (e) => {
      if (!profileRef.current?.contains(e.target)) setProfileOpen(false);
    };
    const escape = (e) => {
      if (e.key !== "Escape") return;
      setMobileOpen(false);
      setProfileOpen(false);
    };
    window.addEventListener("mousedown", close);
    window.addEventListener("keydown", escape);
    return () => {
      window.removeEventListener("mousedown", close);
      window.removeEventListener("keydown", escape);
    };
  }, []);

  const toggleTheme = () => {
    const next = theme === "dark" ? "light" : "dark";
    setTheme(next);
    if (next === "dark") document.documentElement.dataset.theme = "dark";
    else delete document.documentElement.dataset.theme;
    try {
      localStorage.setItem("omni-theme", next);
    } catch {
      /* storage unavailable */
    }
  };

  if (loading || !session) return <p className="center">Loading…</p>;

  const groups = navGroupsFor(role);
  const items = navFor(role);
  const current = navItemForPath(pathname);
  const allowed = Boolean(role) && (!current || current.roles.includes(role));
  const rail = collapsed && !narrow;
  const roleLabel = `${role ? ROLE_LABELS[role] || role : "No access yet"}${isDemoAuth ? " (Demo)" : ""}`;
  const name = displayName || user?.email || "";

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
        <p>This page is available to {current?.roles.includes("super_admin") ? "Super Admins" : "Executives"} only.</p>
      </Notice>
    );
  }

  return (
    <div className={`app theme-root theme-${theme} ${collapsed ? "rail" : ""}`}>
      <aside id="app-navigation" className={`sidebar ${mobileOpen ? "open" : ""}`} inert={narrow && !mobileOpen ? true : undefined} aria-label="Application navigation">
        <div className="sidebar-head">
          <Brand href={homeFor(role)} compact={rail} />
          {narrow ? (
            <button type="button" className="icon-btn" aria-label="Close navigation" onClick={() => setMobileOpen(false)}>
              <X size={18} aria-hidden="true" />
            </button>
          ) : null}
        </div>
        <nav className="sidebar-nav" aria-label="Primary navigation">
          {groups.map(({ label, items: links }, index) => {
            const expanded = rail || !closedGroups.includes(label);
            return (
              <div className="nav-group" key={label}>
                <button
                  type="button"
                  className="nav-group-trigger"
                  aria-expanded={expanded}
                  aria-controls={`nav-group-${index}`}
                  onClick={() => setClosedGroups(expanded ? [...closedGroups, label] : closedGroups.filter((g) => g !== label))}
                >
                  {label}
                  <ChevronRight size={14} className="icon" aria-hidden="true" />
                </button>
                <div className="nav-links" id={`nav-group-${index}`} hidden={!expanded}>
                  {links.map((item) => {
                    const active = current?.href === item.href;
                    return (
                      <Link
                        key={item.href}
                        href={item.href}
                        className={active ? "nav-link active" : "nav-link"}
                        aria-current={active ? "page" : undefined}
                        aria-label={item.label}
                        title={rail ? item.label : undefined}
                      >
                        <NavIcon name={item.icon} />
                        <span>{item.label}</span>
                      </Link>
                    );
                  })}
                </div>
              </div>
            );
          })}
        </nav>
        <div className="sidebar-foot">
          <div className="demo-pill" title={isDemoAuth ? "Demo data, browser only" : "Live warehouse data"}>
            <span /> <b>{isDemoAuth ? "Demo data" : "Live warehouse"}</b>
          </div>
          <div className="sidebar-account" title={user?.email || ""}>
            <span className="avatar">{initials(name)}</span>
            <span className="side-user">
              <strong className="truncate">{name}</strong>
              <small>{roleLabel}</small>
            </span>
            <button type="button" className="icon-btn" onClick={signOut} aria-label="Sign out" title="Sign out">
              <LogOut size={16} aria-hidden="true" />
            </button>
          </div>
        </div>
      </aside>
      {mobileOpen && narrow ? <div className="sidebar-scrim" onClick={() => setMobileOpen(false)} /> : null}
      <div className="workspace" inert={mobileOpen && narrow ? true : undefined}>
        <header className="topbar">
          <div className="topbar-left">
            <button
              type="button"
              className="icon-btn"
              aria-label={narrow ? "Open navigation" : collapsed ? "Expand navigation" : "Collapse navigation"}
              title={narrow ? "Open navigation" : collapsed ? "Expand navigation" : "Collapse navigation"}
              aria-expanded={narrow ? mobileOpen : !collapsed}
              aria-controls="app-navigation"
              onClick={() => (narrow ? setMobileOpen(!mobileOpen) : setCollapsed(!collapsed))}
            >
              {narrow ? <Menu size={18} aria-hidden="true" /> : <PanelLeft size={18} aria-hidden="true" />}
            </button>
            <nav className="breadcrumbs" aria-label="Breadcrumb">
              <span>Workspace</span>
              <ChevronRight size={13} className="icon" aria-hidden="true" />
              <strong aria-current="page">{current?.label || APP_NAME}</strong>
            </nav>
          </div>
          <div className="topbar-actions">
            {role === "super_admin" && !isDemoAuth ? (
              <Link
                href="/data-integration"
                className={`badge ${aal === "aal2" ? "badge-success" : "badge-warning"}`}
                title={aal === "aal2" ? "TOTP MFA verified (aal2)" : "Session is aal1 — click to verify MFA for live writes"}
                style={{ textDecoration: "none" }}
              >
                <span className="badge-dot" />
                {aal === "aal2" ? "MFA aal2" : "MFA aal1"}
              </Link>
            ) : null}
            {role === "store_user" && orgCode ? (
              <span className="badge badge-info">
                <span className="badge-dot" />
                {orgCode}
              </span>
            ) : null}
            <button type="button" className="header-search" aria-label="Find a module (Ctrl+K)" title="Find a module (Ctrl+K)" onClick={() => setFinderOpen(true)}>
              <Search size={17} aria-hidden="true" />
              <span>Find a module…</span>
              <kbd className="muted small" style={{ marginLeft: "6px", fontSize: "11px", opacity: 0.75 }}>Ctrl+K</kbd>
            </button>
            <button
              type="button"
              className="icon-btn"
              aria-label={`Switch to ${theme === "dark" ? "light" : "dark"} theme`}
              title={`Switch to ${theme === "dark" ? "light" : "dark"} theme`}
              onClick={toggleTheme}
            >
              {theme === "dark" ? <Sun size={18} aria-hidden="true" /> : <Moon size={18} aria-hidden="true" />}
            </button>
            {isActive ? <NotificationBell /> : null}
            <div ref={profileRef} className="profile-area">
              <button type="button" className="profile-btn" aria-label="Profile menu" aria-expanded={profileOpen} onClick={() => setProfileOpen(!profileOpen)}>
                <span className="avatar">{initials(name)}</span>
                <span className="profile-label">
                  <strong className="truncate" title={user?.email || ""}>
                    {name}
                  </strong>
                  <small>{roleLabel}</small>
                </span>
                <ChevronRight size={14} className="icon" aria-hidden="true" />
              </button>
              {profileOpen ? (
                <div className="profile-menu">
                  {role === "super_admin" ? (
                    <>
                      <Link href="/settings" className="profile-menu-item">
                        <SettingsIcon size={16} aria-hidden="true" /> Settings
                      </Link>
                      <hr />
                    </>
                  ) : null}
                  <button type="button" className="profile-menu-item" onClick={signOut}>
                    <LogOut size={16} aria-hidden="true" /> Sign out
                  </button>
                </div>
              ) : null}
            </div>
          </div>
        </header>
        <main tabIndex={-1} className="workspace-main">
          <div className="page">{content}</div>
        </main>
      </div>
      {finderOpen ? <ModuleFinder items={items} onClose={() => setFinderOpen(false)} /> : null}
    </div>
  );
}
