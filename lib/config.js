// Central place to adjust the app as it grows.

export const APP_NAME = "OmniSpace";
export const APP_TAGLINE = "Operations";

// The browser-only practice dataset (Demo data) and the demo sign-in are for local review only. They are off unless
// NEXT_PUBLIC_DEMO_MODE=true is set at build time, so the deployed site shows only the warehouse and never a
// demo switch, banner or sign-in. Set it in .env.local for a preview with no Supabase project.
export const DEMO_ENABLED = process.env.NEXT_PUBLIC_DEMO_MODE === "true";

// Organizations in the registry (used by the legacy per-organization dashboard components).
export const ORGS = {
  psg: { name: "PSG" },
  kph: { name: "KPH" },
  zpu: { name: "ZPU" },
};
export const ORG_CODES = Object.keys(ORGS);

// Roles come from the central database (api.whoami(), backed by app.profiles), never from the login token.
export const ROLES = { SUPER_ADMIN: "super_admin", EXECUTIVE: "executive" };
export const ROLE_LABELS = { super_admin: "Super Admin", executive: "Executive" };

const ALL = [ROLES.SUPER_ADMIN, ROLES.EXECUTIVE];
const ADMIN = [ROLES.SUPER_ADMIN];
const EXEC = [ROLES.EXECUTIVE];

// Sidebar navigation, in display order. `roles` lists who sees the item AND who may open the page.
// Executives: dashboards, organization views, analytics and reports (master prompt, section 4).
// Super Admin only: data integration, user management, activity logs and settings.
// This is convenience, not security: the database enforces every permission on its own (RLS + RPC checks).
export const NAV = [
  // Executives only: the specification gives Super Admins their own portal, starting at the System Dashboard.
  { href: "/executive", label: "Executive View", icon: "executive", roles: EXEC, group: "Overview" },
  { href: "/admin/dashboard", label: "System Dashboard", icon: "system", roles: ADMIN, group: "Overview" },
  { href: "/dashboard", label: "Dashboard", icon: "dashboard", roles: ALL, group: "Overview" },
  { href: "/organizations", label: "Organizations", icon: "organizations", roles: ALL, group: "Business analytics" },
  { href: "/bi-analytics", label: "BI Analytics", icon: "analytics", roles: ALL, group: "Business analytics" },
  // System Documentation 19.1: the Report Center is the OLAP Explorer's second tab; /reports redirects there.
  { href: "/olap-explorer", label: "OLAP Explorer", icon: "olap", roles: ALL, group: "Advanced analytics" },
  { href: "/data-integration", label: "Data Integration", icon: "integration", roles: ADMIN, group: "Data engineering" },
  { href: "/users", label: "User Management", icon: "users", roles: ADMIN, group: "Data governance" },
  { href: "/activity-logs", label: "Activity Logs", icon: "activity", roles: ADMIN, group: "Data governance" },
  { href: "/settings", label: "Settings", icon: "settings", roles: ADMIN, group: "System" },
];

// Where people land after signing in (specification: "land on assigned portal"): Executives on the Executive View,
// Super Admins on the System Dashboard. HOME_PATH is the default before the role is known.
export const HOME_PATH = "/executive";
export const homeFor = (role) => (role === ROLES.SUPER_ADMIN ? "/admin/dashboard" : HOME_PATH);

export const navFor = (role) => NAV.filter((item) => item.roles.includes(role));

// The nav entry that owns a path (exact match or a sub-path), or null.
export const navItemForPath = (pathname) =>
  NAV.find((item) => pathname === item.href || pathname.startsWith(`${item.href}/`)) || null;
