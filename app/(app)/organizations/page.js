import OrganizationsScreen from "../../../components/OrganizationsScreen";

export const metadata = { title: "Organizations" };

export default async function OrganizationsPage({ searchParams }) {
  const params = (await searchParams) || {};
  const org = typeof params.org === "string" ? params.org : "";
  return <OrganizationsScreen initialOrg={org} />;
}
