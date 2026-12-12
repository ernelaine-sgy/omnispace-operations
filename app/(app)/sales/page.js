import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Sales" };

export default function SalesPage() {
  return <ComingSoon title="Sales" views={["order_lines", "products", "control_totals"]} />;
}
