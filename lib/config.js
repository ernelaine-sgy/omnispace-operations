// Central place to adjust the app as it grows.

export const APP_NAME = "OmniSpace";
export const APP_TAGLINE = "Operations";

// The browser-only practice dataset (Demo data) and the demo sign-in are for local review only. They are off unless
// NEXT_PUBLIC_DEMO_MODE=true is set at build time, so the deployed site shows only the warehouse and never a
// demo switch, banner or sign-in. Set it in .env.local for a preview with no Supabase project.
export const DEMO_ENABLED = process.env.NEXT_PUBLIC_DEMO_MODE === "true";

// Roles come from the central database (api.whoami(), backed by app.profiles), never from the login token.
export const ROLES = { SUPER_ADMIN: "super_admin", EXECUTIVE: "executive", STORE_USER: "store_user" };
export const ROLE_LABELS = { super_admin: "Super Admin", executive: "Executive", store_user: "Store Account" };

const ALL = [ROLES.SUPER_ADMIN, ROLES.EXECUTIVE];
const ALL_WITH_STORE = [ROLES.SUPER_ADMIN, ROLES.EXECUTIVE, ROLES.STORE_USER];
const ADMIN = [ROLES.SUPER_ADMIN];
const EXEC = [ROLES.EXECUTIVE];

// Sidebar navigation. `roles` lists who sees the item AND who may open the page; `group` names its sidebar section,
// per role where the two portals file it differently (the owner's portal design: Overview, Business intelligence,
// Data engineering, Administration). This is convenience, not security: the database enforces every permission
// on its own (RLS + RPC checks).
export const NAV = [
  // Executives only: Super Admins have their own portal, starting at the System Dashboard.
  { href: "/executive", label: "Executive Dashboard", icon: "executive", roles: EXEC, group: "Overview" },
  { href: "/admin/dashboard", label: "System Dashboard", icon: "system", roles: ADMIN, group: "Overview" },
  // Insights, actions and their outcomes (Enterprise BI specification 12). Both roles: Executives act on business
  // insights, Super Admins on data-quality insights.
  { href: "/action-center", label: "Action Center", icon: "actions", roles: ALL, group: "Overview" },
  {
    href: "/organizations",
    label: "Organizations",
    icon: "organizations",
    roles: ALL_WITH_STORE,
    group: { executive: "Overview", super_admin: "Data engineering", store_user: "Overview" },
  },
  { href: "/collaboration", label: "Collaboration", icon: "actions", roles: ALL_WITH_STORE, group: "Overview" },
  { href: "/data-integration", label: "Data Integration", icon: "integration", roles: ADMIN, group: "Data engineering" },
  { href: "/governance", label: "Quality & Risk", icon: "dictionary", roles: ALL, group: "Data engineering" },
  { href: "/bi-analytics", label: "BI Analytics", icon: "analytics", roles: ALL_WITH_STORE, group: "Business intelligence" },
  // The Report Center is the OLAP Explorer's second tab (/reports redirects there), so it has no separate entry.
  { href: "/olap-explorer", label: "OLAP Explorer", icon: "olap", roles: ALL_WITH_STORE, group: "Business intelligence" },
  { href: "/kpi-dictionary", label: "KPI Dictionary", icon: "dictionary", roles: ALL_WITH_STORE, group: "Business intelligence" },
  { href: "/users", label: "Users & Roles", icon: "users", roles: ADMIN, group: "Administration" },
  { href: "/activity-logs", label: "Activity Logs", icon: "activity", roles: ADMIN, group: "Administration" },
  { href: "/settings", label: "Settings", icon: "settings", roles: ADMIN, group: "Administration" },
];

const GROUP_ORDER = {
  executive: ["Overview", "Data engineering", "Business intelligence"],
  super_admin: ["Overview", "Data engineering", "Business intelligence", "Administration"],
  store_user: ["Overview", "Business intelligence"],
};

export const groupOf = (item, role) => (typeof item.group === "string" ? item.group : item.group?.[role]) || "Workspace";

// Where people land after signing in (specification: "land on assigned portal"): Executives on the Executive Dashboard,
// Super Admins on the System Dashboard. HOME_PATH is the default before the role is known.
export const HOME_PATH = "/executive";
export const homeFor = (role) =>
  role === ROLES.SUPER_ADMIN ? "/admin/dashboard" : role === ROLES.STORE_USER ? "/organizations" : HOME_PATH;

// The role's sidebar items, in sidebar order (grouped).
export const navFor = (role) => navGroupsFor(role).flatMap((g) => g.items);

// The role's sidebar sections: [{ label, items }].
export function navGroupsFor(role) {
  const items = NAV.filter((item) => item.roles.includes(role));
  const order = GROUP_ORDER[role] || [];
  const labels = [...new Set([...order, ...items.map((item) => groupOf(item, role))])];
  return labels
    .map((label) => ({ label, items: items.filter((item) => groupOf(item, role) === label) }))
    .filter((g) => g.items.length);
}

// The nav entry that owns a path (exact match or a sub-path), or null.
export const navItemForPath = (pathname) =>
  NAV.find((item) => pathname === item.href || pathname.startsWith(`${item.href}/`)) || null;
