import {
  Building2,
  ChartLine,
  Clock,
  Database,
  FileText,
  Gauge,
  Activity,
  LayoutGrid,
  Table2,
  Settings,
  UserCog,
} from "lucide-react";

// One icon per navigation item (keys match `icon` in lib/config.js NAV).
const ICONS = {
  executive: Gauge,
  system: Activity,
  dashboard: LayoutGrid,
  organizations: Building2,
  analytics: ChartLine,
  reports: FileText,
  olap: Table2,
  integration: Database,
  users: UserCog,
  activity: Clock,
  settings: Settings,
};

export default function NavIcon({ name, size = 18 }) {
  const Icon = ICONS[name] || LayoutGrid;
  return <Icon size={size} strokeWidth={1.8} aria-hidden="true" focusable="false" />;
}
