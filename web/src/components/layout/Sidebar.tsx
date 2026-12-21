import { BarChart3, Bot, ChevronLeft, Command, LogOut, Radar, Settings2, UserRound } from "lucide-react";
import type { LegalTab, View } from "@/lib/types";

interface SidebarProps {
  view: View;
  setView: (view: View) => void;
  collapsed: boolean;
  setCollapsed: (value: boolean) => void;
  isOwner: boolean;
  ownerName: string;
  hotCount: number;
  hasRunningJob: boolean;
  onAuthAction: () => void;
  onOpenLegal: (tab: LegalTab) => void;
}

export default function Sidebar({
  view,
  setView,
  collapsed,
  setCollapsed,
  isOwner,
  ownerName,
  hotCount,
  hasRunningJob,
  onAuthAction,
  onOpenLegal,
}: SidebarProps) {
  const items: { id: View; label: string; icon: typeof Command; badge?: string }[] = [
    { id: "dashboard", label: "Command Center", icon: Command },
    { id: "leads", label: "Lead Explorer", icon: BarChart3, badge: `${hotCount} hot` },
    {
      id: "scraper",
      label: "Auto-Scraper & Queue",
      icon: Bot,
      badge: hasRunningJob ? "Live" : "Cron",
    },
    { id: "settings", label: "Quota & Settings", icon: Settings2 },
  ];

  return (
    <aside className={`sidebar ${collapsed ? "sidebar-collapsed" : ""}`}>
      <div className="brand">
        <div className="brand-mark">
          <Radar size={19} />
        </div>
        {!collapsed && (
          <>
            <span>ProspectIQ</span>
            <b>v3.0</b>
          </>
        )}
      </div>
      <nav>
        <span className="nav-label">{collapsed ? "•••" : "Workspace"}</span>
        {items.map((item) => (
          <button
            key={item.id}
            className={`nav-item ${view === item.id ? "active" : ""}`}
            onClick={() => setView(item.id)}
          >
            <item.icon size={18} />
            {!collapsed && (
              <>
                <span>{item.label}</span>
                {item.badge && (
                  <em className={item.badge === "Live" ? "live" : ""}>{item.badge}</em>
                )}
              </>
            )}
          </button>
        ))}
      </nav>
      <div className="sidebar-bottom">
        {!collapsed && (
          <div className="worker-card">
            <div className="worker-title">
              <span className="status-dot" /> {hasRunningJob ? "Worker active" : "Worker online"}
            </div>
            <p>Next auto-scrape</p>
            <strong>Every 4h · Auto-paced</strong>
          </div>
        )}
        <button
          className="profile-button"
          onClick={onAuthAction}
          title={isOwner ? "Sign out of live workspace" : "Sign in as Owner"}
        >
          <div className="avatar">
            {isOwner ? <LogOut size={15} /> : <UserRound size={16} />}
          </div>
          {!collapsed && (
            <div>
              <strong>{isOwner ? ownerName : "Portfolio preview"}</strong>
              <span>{isOwner ? "Live prospectiq.* · Sign out" : "Dummy data · Owner sign in"}</span>
            </div>
          )}
        </button>
        {!collapsed && (
          <div className="sidebar-legal">
            <button type="button" onClick={() => onOpenLegal("privacy")}>
              Privacy
            </button>
            <span>·</span>
            <button type="button" onClick={() => onOpenLegal("terms")}>
              Terms
            </button>
            <span>·</span>
            <button type="button" onClick={() => onOpenLegal("data-deletion")}>
              Deletion
            </button>
          </div>
        )}
        <button className="collapse-button" onClick={() => setCollapsed(!collapsed)}>
          <ChevronLeft size={16} />
          <span>{!collapsed && "Collapse"}</span>
        </button>
      </div>
    </aside>
  );
}
