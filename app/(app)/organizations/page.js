import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Organizations" };

export default function OrganizationsPage() {
  return (
    <ComingSoon
      title="Organizations"
      subtitle="The three organizations and their status"
      about="Organization registry, approval status and per-organization performance."
      blockedBy="organization dashboards (analytics milestone); the registry already exists in the database"
    />
  );
}
