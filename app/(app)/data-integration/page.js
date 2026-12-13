import DataIntegrationView from "../../../components/DataIntegrationView";

export const metadata = { title: "Data Integration" };

// Super Admin only: the sidebar hides it from Executives and AppShell refuses the page for them; the database refuses
// every call behind it anyway (api.admin_connection_overview, v_sync_log and v_quarantine RLS, admin_gate + MFA).
export default function DataIntegrationPage() {
  return <DataIntegrationView />;
}
