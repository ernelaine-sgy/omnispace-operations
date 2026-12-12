import AppShell from "../../components/AppShell";

// Every page inside app/(app)/ requires sign-in and gets the sidebar.
export default function AppLayout({ children }) {
  return <AppShell>{children}</AppShell>;
}
