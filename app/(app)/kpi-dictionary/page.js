import { redirect } from "next/navigation";

// The KPI Dictionary page was removed (Dec 2026). Old links and bookmarks land on BI Analytics, whose cards say
// in their own words what each figure counts.
export default function KpiDictionaryPage() {
  redirect("/bi-analytics");
}
