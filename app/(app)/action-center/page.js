import ActionCenterScreen from "../../../components/ActionCenterScreen";

export const metadata = { title: "Action Center" };

export default async function ActionCenterPage({ searchParams }) {
  const params = (await searchParams) || {};
  const num = (v) => (typeof v === "string" && /^\d{1,12}$/.test(v) ? v : null);
  const tab = ["insights", "actions", "rules"].includes(params.tab) ? params.tab : "insights";
  return <ActionCenterScreen initialInsight={num(params.insight)} initialAction={num(params.action)} initialTab={tab} />;
}
