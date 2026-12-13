// Central place to adjust the app as it grows.

export const APP_NAME = "OmniSpace";
export const APP_TAGLINE = "Operations";

// Organizations shown on the dashboards. Codes are the warehouse org_code (org.organization). Colours are chart
// accents only. ZPU is listed as pending until its adapter exists (decision D9).
export const ORGS = {
  PSG: { name: "ProSportsGear PH", short: "PSG", color: "#2f6fed" },
  KPOP: { name: "KpopHAVEN PH", short: "KPOP", color: "#c2410c" },
  ZPU_PENDING: { name: "ZPU Computers PH", short: "ZPU", color: "#64748b", pending: true },
};

// Channel types in the warehouse (amendment A3): Unmapped = the store sends no walk-in/online information.
export const CHANNELS = ["Walk-in", "Online", "Unmapped"];

// Roles come from the central database (api.whoami(), backed by app.profiles), never from the login token.
export const ROLES = { SUPER_ADMIN: "super_admin", EXECUTIVE: "executive" };
export const ROLE_LABELS = { super_admin: "Super Admin", executive: "Executive" };

const ALL = [ROLES.SUPER_ADMIN, ROLES.EXECUTIVE];
const ADMIN = [ROLES.SUPER_ADMIN];

// Sidebar navigation, in display order. `roles` lists who sees the item AND who may open the page.
// Executives: dashboards, organization views, analytics and reports (master prompt, section 4).
// Super Admin only: data integration, user management, activity logs and settings.
// This is convenience, not security: the database enforces every permission on its own (RLS + RPC checks).
export const NAV = [
  { href: "/dashboard", label: "Dashboard", icon: "dashboard", roles: ALL },
  { href: "/organizations", label: "Organizations", icon: "organizations", roles: ALL },
  { href: "/bi-analytics", label: "BI Analytics", icon: "analytics", roles: ALL },
  { href: "/reports", label: "Report Center", icon: "reports", roles: ALL },
  { href: "/data-integration", label: "Data Integration", icon: "integration", roles: ADMIN },
  { href: "/users", label: "User Management", icon: "users", roles: ADMIN },
  { href: "/activity-logs", label: "Activity Logs", icon: "activity", roles: ADMIN },
  { href: "/settings", label: "Settings", icon: "settings", roles: ADMIN },
];

export const navFor = (role) => NAV.filter((item) => item.roles.includes(role));

// The nav entry that owns a path (exact match or a sub-path), or null.
export const navItemForPath = (pathname) =>
  NAV.find((item) => pathname === item.href || pathname.startsWith(`${item.href}/`)) || null;
