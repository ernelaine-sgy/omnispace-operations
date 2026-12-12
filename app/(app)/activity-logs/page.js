import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Activity Logs" };

export default function ActivityLogsPage() {
  return (
    <ComingSoon
      title="Activity Logs"
      subtitle="Audit trail"
      about="Every administrative action recorded in the append-only audit log (Super Admin only)."
      blockedBy="the admin screens; the audit log already exists"
    />
  );
}
