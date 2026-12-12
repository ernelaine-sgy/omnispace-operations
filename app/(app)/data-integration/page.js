import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Data Integration" };

export default function DataIntegrationPage() {
  return (
    <ComingSoon
      title="Data Integration"
      subtitle="Source systems and synchronization"
      about="Source systems, sync batches, checkpoints, sync log and quarantine review (Super Admin only)."
      blockedBy="decision D3 (how the worker connects to each source); the tables already exist"
    />
  );
}
