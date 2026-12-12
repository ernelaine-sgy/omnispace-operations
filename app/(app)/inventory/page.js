import ComingSoon from "../../../components/ComingSoon";

export const metadata = { title: "Inventory" };

export default function InventoryPage() {
  return <ComingSoon title="Inventory" views={["inventory_snapshots", "products"]} />;
}
