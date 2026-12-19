import { BookOpen, Building2, ChartLine, Clock, Database, FileText, LayoutGrid, ListChecks, Settings, Users } from "lucide-react";

// One icon per navigation item (keys match `icon` in lib/config.js NAV), the same set as the portal design.
const ICONS = {
  executive: LayoutGrid,
  system: LayoutGrid,
  organizations: Building2,
  analytics: ChartLine,
  reports: FileText,
  olap: LayoutGrid,
  integration: Database,
  users: Users,
  activity: Clock,
  settings: Settings,
  actions: ListChecks,
  dictionary: BookOpen,
};

export default function NavIcon({ name, size = 18 }) {
  const Icon = ICONS[name] || LayoutGrid;
  return <Icon size={size} strokeWidth={1.8} aria-hidden="true" focusable="false" />;
}
