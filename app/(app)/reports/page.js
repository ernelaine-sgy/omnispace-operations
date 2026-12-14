import { redirect } from "next/navigation";

// System Documentation 19.1: the Report Center moved into the OLAP Explorer as its second tab.
export default function ReportsPage() {
  redirect("/olap-explorer?tab=reports");
}
