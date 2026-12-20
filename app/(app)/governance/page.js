import { redirect } from "next/navigation";

// The Quality & Risk module was removed (Dec 2026). Old links and bookmarks land on Data Integration, where source
// connections, sync batches and reconciliation live. Each organization's data quality issues and risks still show, read-only, on its
// Organizations page under Forecasts & Risks.
export default function GovernancePage() {
  redirect("/data-integration");
}
