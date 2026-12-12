import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Dashboard" };

export default function DashboardPage() {
  return (
    <ComingSoon
      title="Dashboard"
      subtitle="Operations overview"
      about="Company-wide KPIs across ProSportsGear PH, KpopHAVEN PH and ZPU Computers PH."
      blockedBy="the warehouse and analytics milestones (fact-table grain approval, decisions D1, D2, D10)"
    />
  );
}
