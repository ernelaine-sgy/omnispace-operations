import OlapExplorer from "../../../components/olap/OlapExplorer";

export const metadata = { title: "OLAP Explorer" };

// System Documentation 19.1: OLAP Explorer, View and run for Executive and Super Admin.
// The Report Center lives here as the second tab (?tab=reports).
export default async function OlapExplorerPage({ searchParams }) {
  const params = (await searchParams) || {};
  const tab = params.tab === "reports" ? "reports" : "explorer";
  return <OlapExplorer initialTab={tab} />;
}
