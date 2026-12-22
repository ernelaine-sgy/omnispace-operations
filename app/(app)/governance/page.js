import { redirect } from "next/navigation";

// The Quality & Risk module was removed (Dec 2026), and the Forecasting & Risks feature with it (migration 63). Old links
// and bookmarks land on Data Integration, where source connections, sync batches and reconciliation live.
export default function GovernancePage() {
  redirect("/data-integration");
}
