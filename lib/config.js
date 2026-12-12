// Central place to adjust the app as it grows.

export const APP_NAME = "OmniSpace";

// Organizations. The key must match the Supabase schema suffix (api_<key>)
// and the `org` value stored in each user's app_metadata.
export const ORGS = {
  psg: { name: "PSG" },
  kph: { name: "KPH" },
  zpu: { name: "ZPU" },
};
export const ORG_CODES = Object.keys(ORGS);

// Sidebar navigation. Set `ready: false` for pages that are still stubs.
// To add a page: create app/(app)/<route>/page.js, then add an entry here.
export const NAV = [
  { href: "/dashboard", label: "Dashboard", ready: true },
  { href: "/sales", label: "Sales", ready: false },
  { href: "/inventory", label: "Inventory", ready: false },
  { href: "/returns", label: "Returns", ready: false },
  { href: "/expenses", label: "Expenses", ready: false },
];
