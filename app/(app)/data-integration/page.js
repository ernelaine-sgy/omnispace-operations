import { redirect } from "next/navigation";

// Data Integration became tabs of the System Dashboard (22 Dec 2026). Old links and bookmarks open the same tab there,
// or Connections & Sync, which was this page's first tab.
export default async function DataIntegrationPage({ searchParams }) {
  const params = (await searchParams) || {};
  const tab = typeof params.tab === "string" && /^[a-z]+$/.test(params.tab) ? params.tab : "connections";
  redirect(`/admin/dashboard?tab=${tab}`);
}
