import { redirect } from "next/navigation";

// The old shared Dashboard repeated the Executive Dashboard (for Executives) and the System Dashboard (for Super
// Admins), so it was removed. Old links land on the signed-in person's own home page.
export default function DashboardPage() {
  redirect("/");
}
