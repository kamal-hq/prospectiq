import type { ApiProvider, ApiQuotaRow } from "@/lib/types";

const PROVIDER_META: Record<ApiProvider, { label: string; color: string; fallbackDay: number }> = {
  serpapi: { label: "SerpApi", color: "var(--quota-lime)", fallbackDay: 3 },
  brave: { label: "Brave Search", color: "var(--quota-sky)", fallbackDay: 1 },
  hunter: { label: "Hunter.io", color: "var(--quota-indigo)", fallbackDay: 23 },
};

interface SerpKeyMeta {
  used?: number;
  limit?: number;
  left?: number;
  renewal_day?: number;
}

function formatUtcDate(date: Date): string {
  return date.toLocaleDateString("en-US", {
    month: "short",
    day: "2-digit",
    year: "numeric",
    timeZone: "UTC",
  });
}

function nextRenewalForDay(dayOfMonth: number): Date {
  const now = new Date();
  let year = now.getUTCFullYear();
  let month = now.getUTCMonth();
  const lastDom = new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
  let candidate = new Date(Date.UTC(year, month, Math.min(dayOfMonth, lastDom)));
  if (candidate.getTime() <= now.getTime()) {
    month += 1;
    if (month > 11) {
      month = 0;
      year += 1;
    }
    const nextLastDom = new Date(Date.UTC(year, month + 1, 0)).getUTCDate();
    candidate = new Date(Date.UTC(year, month, Math.min(dayOfMonth, nextLastDom)));
  }
  return candidate;
}

function formatProviderReset(quota: ApiQuotaRow): string {
  if (quota.reset_at) {
    const parsed = new Date(quota.reset_at);
    if (!Number.isNaN(parsed.getTime())) {
      return formatUtcDate(parsed);
    }
  }
  return formatUtcDate(nextRenewalForDay(PROVIDER_META[quota.provider].fallbackDay));
}

function formatMonthDayForDay(dayOfMonth: number): string {
  return nextRenewalForDay(dayOfMonth).toLocaleDateString("en-US", {
    month: "short",
    day: "2-digit",
    timeZone: "UTC",
  });
}

function buildQuotaSubtext(quota: ApiQuotaRow, large: boolean, remaining: number): string {
  const resetDate = formatProviderReset(quota);
  const meta = (quota.metadata ?? {}) as Record<string, unknown>;

  if (quota.provider === "hunter") {
    return large
      ? `Resets ${resetDate} · 0-email refunds enabled`
      : `${remaining.toLocaleString()} credits · Resets ${resetDate}`;
  }

  if (quota.provider === "brave") {
    const autoCap = typeof meta.auto_cap === "number" ? meta.auto_cap : 990;
    return large
      ? `Resets ${resetDate} · ${autoCap.toLocaleString()} auto cap ($0 free tier)`
      : `${remaining.toLocaleString()} available · ${autoCap.toLocaleString()} auto cap`;
  }

  // SerpApi dual-key summary
  const keysMap = meta.keys as Record<string, SerpKeyMeta> | undefined;
  const reserve = typeof meta.manual_reserve === "number" ? meta.manual_reserve : 50;
  const autoCap =
    typeof meta.auto_cap === "number" ? meta.auto_cap : Math.max(0, quota.monthly_limit - reserve);

  if (large && keysMap && (keysMap.key1 || keysMap.key2)) {
    const parts: string[] = [`${autoCap} auto · ${reserve} manual reserve`];
    if (keysMap.key1) {
      const u1 = keysMap.key1.used ?? 0;
      const l1 = keysMap.key1.limit ?? 250;
      const d1 = formatMonthDayForDay(keysMap.key1.renewal_day ?? 3);
      parts.push(`Key 1: ${u1}/${l1} (${d1})`);
    }
    if (keysMap.key2) {
      const u2 = keysMap.key2.used ?? 0;
      const l2 = keysMap.key2.limit ?? 250;
      const d2 = formatMonthDayForDay(keysMap.key2.renewal_day ?? 8);
      parts.push(`Key 2: ${u2}/${l2} (${d2})`);
    }
    return parts.join(" · ");
  }

  if (quota.monthly_limit >= 500) {
    return large
      ? `Resets ${resetDate} · ${autoCap} auto · ${reserve} manual reserve`
      : `${remaining.toLocaleString()} left (${autoCap} auto / ${reserve} manual)`;
  }

  return large ? `Resets ${resetDate}` : `${remaining.toLocaleString()} credits available`;
}

export default function QuotaGuard({
  quotas,
  large = false,
}: {
  quotas: ApiQuotaRow[];
  large?: boolean;
}) {
  return (
    <div className={large ? "quota-grid" : "quota-list"}>
      {quotas.map((quota) => {
        const meta = PROVIDER_META[quota.provider];
        const pct =
          quota.monthly_limit > 0
            ? Math.min(100, Math.round((quota.calls_used / quota.monthly_limit) * 100))
            : 0;
        const remaining = Math.max(0, quota.monthly_limit - quota.calls_used);
        return (
          <div className={large ? "quota-card" : "quota-row"} key={quota.provider}>
            <div className="quota-meta">
              <strong>{meta.label}</strong>
              <span className="mono">
                {quota.calls_used.toLocaleString()} / {quota.monthly_limit.toLocaleString()}
              </span>
            </div>
            {large && (
              <div className="quota-big mono">
                {pct}
                <small>%</small>
              </div>
            )}
            <div className="progress">
              <i style={{ width: `${pct}%`, background: meta.color }} />
            </div>
            <p>{buildQuotaSubtext(quota, large, remaining)}</p>
          </div>
        );
      })}
    </div>
  );
}
