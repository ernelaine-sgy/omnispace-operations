import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Settings" };

export default function SettingsPage() {
  return (
    <ComingSoon
      title="Settings"
      subtitle="Platform settings"
      about="Workspace name, sync interval, default date range and the admin-MFA requirement (Super Admin only)."
      blockedBy="the admin screens; validated settings already exist in the database"
    />
  );
}
