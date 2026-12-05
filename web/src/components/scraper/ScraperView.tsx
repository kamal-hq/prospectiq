import {
  AlertTriangle,
  Check,
  CirclePlus,
  ExternalLink,
  LockKeyhole,
  Play,
  RotateCcw,
  Search,
  Sparkles,
  X,
} from "lucide-react";
import { useMemo, useState, type FormEvent } from "react";
import {
  EVERGREEN_NICHES,
  NICHE_VERTICALS,
  SUGGESTED_CITIES,
  suggestFreshPairs,
} from "@/data/nichesBank";
import type { ScrapeJob, TargetQueueItem } from "@/lib/types";
import { safeExternalUrl } from "@/lib/urlSafety";

interface ScraperViewProps {
  isOwner: boolean;
  queue: TargetQueueItem[];
  jobs: ScrapeJob[];
  onDispatch: (payload: { cities: string[]; niches: string[]; max_results: number }) => Promise<void>;
  onToggleTarget: (id: string, enabled: boolean) => void;
  onAddTarget: (city: string, industry: string) => void;
  onResetTarget?: (id: string) => void;
  onRequireAuth: () => void;
}

type HealthTone = "fresh" | "healthy" | "watch" | "highdup" | "cooldown" | "exhausted";

interface TargetHealthInfo {
  label: string;
  tone: HealthTone;
  dupPct: number | null;
  isSaturated: boolean;
}

function getTargetHealth(row: TargetQueueItem): TargetHealthInfo {
  const nowMs = Date.now();
  const cooldownMs = row.cooldown_until ? new Date(row.cooldown_until).getTime() : NaN;
  const inCooldown = Number.isFinite(cooldownMs) && cooldownMs > nowMs;
  const dupPct =
    row.last_duplicate_rate !== null && row.last_duplicate_rate !== undefined
      ? Math.round(Number(row.last_duplicate_rate) * 100)
      : null;

  if (row.exhausted && (!row.cooldown_until || inCooldown)) {
    return { label: "Exhausted", tone: "exhausted", dupPct, isSaturated: true };
  }
  if (inCooldown) {
    return { label: "Cooldown", tone: "cooldown", dupPct, isSaturated: true };
  }
  if (!row.last_scraped_at) {
    return { label: "Fresh", tone: "fresh", dupPct: null, isSaturated: false };
  }
  if (dupPct !== null && dupPct >= 80) {
    return { label: "High Dupes", tone: "highdup", dupPct, isSaturated: false };
  }
  if (dupPct !== null && dupPct >= 50) {
    return { label: "Watch", tone: "watch", dupPct, isSaturated: false };
  }
  return { label: "Healthy", tone: "healthy", dupPct, isSaturated: false };
}

function pickInitialTargets(queue: TargetQueueItem[]): { cities: string[]; niches: string[] } {
  const ranked = queue
    .filter((q) => q.enabled && !getTargetHealth(q).isSaturated)
    .sort((a, b) => {
      const aFresh = a.last_scraped_at ? 1 : 0;
      const bFresh = b.last_scraped_at ? 1 : 0;
      if (aFresh !== bFresh) return aFresh - bFresh;
      const aDup = a.last_duplicate_rate ?? 0;
      const bDup = b.last_duplicate_rate ?? 0;
      if (aDup !== bDup) return aDup - bDup;
      return a.priority - b.priority;
    });

  if (ranked.length > 0) {
    return { cities: [ranked[0].city], niches: [ranked[0].industry] };
  }

  const fresh = suggestFreshPairs(queue, SUGGESTED_CITIES, 1);
  if (fresh.length > 0) {
    return { cities: [fresh[0].city], niches: [fresh[0].industry] };
  }

  return { cities: ["Dallas, TX"], niches: ["Roofing"] };
}

function formatDuration(startedAt: string, finishedAt: string | null): string {
  const startMs = new Date(startedAt).getTime();
  const endMs = finishedAt ? new Date(finishedAt).getTime() : Date.now();
  const totalSec = Math.max(0, Math.round((endMs - startMs) / 1000));
  const mins = String(Math.floor(totalSec / 60)).padStart(2, "0");
  const secs = String(totalSec % 60).padStart(2, "0");
  return `${mins}:${secs}`;
}

function formatLastRun(iso: string | null): string {
  if (!iso) return "Never";
  const diffMin = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60_000));
  if (diffMin < 1) return "Just now";
  if (diffMin < 60) return `${diffMin}m ago`;
  const diffHr = Math.round(diffMin / 60);
  if (diffHr < 24) return `${diffHr}h ago`;
  return `${Math.round(diffHr / 24)}d ago`;
}

export default function ScraperView({
  isOwner,
  queue,
  jobs,
  onDispatch,
  onToggleTarget,
  onAddTarget,
  onResetTarget,
  onRequireAuth,
}: ScraperViewProps) {
  const initialTargets = useMemo(() => pickInitialTargets(queue), [queue]);
  const [cities, setCities] = useState<string[]>(() => initialTargets.cities);
  const [cityInput, setCityInput] = useState("");
  const [niches, setNiches] = useState<string[]>(() => initialTargets.niches);
  const [nicheInput, setNicheInput] = useState("");
  const [maxResults, setMaxResults] = useState(20);
  const [dispatching, setDispatching] = useState(false);

  const [addingTarget, setAddingTarget] = useState(false);
  const [newCity, setNewCity] = useState("");
  const [newIndustry, setNewIndustry] = useState("");

  const [nicheBankOpen, setNicheBankOpen] = useState(true);
  const [selectedVertical, setSelectedVertical] = useState<string>("All");
  const [nicheSearch, setNicheSearch] = useState("");
  const [queueCity, setQueueCity] = useState<string>(() => SUGGESTED_CITIES[0]);

  const queueByPair = useMemo(() => {
    const map = new Map<string, TargetQueueItem>();
    for (const row of queue) {
      map.set(`${row.city.trim().toLowerCase()}||${row.industry.trim().toLowerCase()}`, row);
    }
    return map;
  }, [queue]);

  const preflightPairs = useMemo(() => {
    const out: Array<{
      key: string;
      city: string;
      niche: string;
      pageNum: number;
      health: TargetHealthInfo | null;
      isSaturated: boolean;
      isHighDup: boolean;
    }> = [];
    for (const city of cities) {
      for (const niche of niches) {
        const key = `${city.trim().toLowerCase()}||${niche.trim().toLowerCase()}`;
        const matched = queueByPair.get(key);
        if (!matched) {
          out.push({
            key,
            city,
            niche,
            pageNum: 1,
            health: null,
            isSaturated: false,
            isHighDup: false,
          });
        } else {
          const health = getTargetHealth(matched);
          const pageNum = Math.floor(matched.next_page_offset / 20) + 1;
          out.push({
            key,
            city,
            niche,
            pageNum,
            health,
            isSaturated: health.isSaturated,
            isHighDup: health.tone === "highdup",
          });
        }
      }
    }
    return out;
  }, [cities, niches, queueByPair]);

  const activeCredits = preflightPairs.filter((p) => !p.isSaturated).length;
  const skippedCredits = preflightPairs.length - activeCredits;
  const hasHighDupWarning = preflightPairs.some((p) => p.isHighDup || p.isSaturated);

  const filteredBankNiches = useMemo(() => {
    const q = nicheSearch.trim().toLowerCase();
    return EVERGREEN_NICHES.filter((item) => {
      if (selectedVertical !== "All" && item.vertical !== selectedVertical) {
        return false;
      }
      if (!q) return true;
      return (
        item.name.toLowerCase().includes(q) ||
        item.vertical.toLowerCase().includes(q) ||
        item.source_vertical.toLowerCase().includes(q)
      );
    });
  }, [selectedVertical, nicheSearch]);

  const addCity = () => {
    const val = cityInput.trim();
    if (val && !cities.includes(val)) setCities([...cities, val]);
    setCityInput("");
  };

  const addNiche = (valRaw?: string) => {
    const val = (valRaw ?? nicheInput).trim();
    if (val && !niches.some((n) => n.toLowerCase() === val.toLowerCase())) {
      setNiches([...niches, val]);
    }
    if (valRaw === undefined) {
      setNicheInput("");
    }
  };

  const handlePickFreshTargets = () => {
    const existingSet = queue.map((q) => ({ city: q.city, industry: q.industry }));
    const candidates = queue
      .filter((q) => q.enabled && !getTargetHealth(q).isSaturated)
      .sort((a, b) => {
        const aFresh = a.last_scraped_at ? 1 : 0;
        const bFresh = b.last_scraped_at ? 1 : 0;
        if (aFresh !== bFresh) return aFresh - bFresh;
        return (a.last_duplicate_rate ?? 0) - (b.last_duplicate_rate ?? 0);
      });

    if (candidates.length > 0 && (!candidates[0].last_scraped_at || (candidates[0].last_duplicate_rate ?? 0) < 0.5)) {
      setCities([candidates[0].city]);
      setNiches([candidates[0].industry]);
      return;
    }

    const activeCities = cities.length ? cities : SUGGESTED_CITIES;
    const fresh = suggestFreshPairs(
      existingSet,
      activeCities.concat(SUGGESTED_CITIES),
      2,
      selectedVertical === "All" ? undefined : selectedVertical,
    );
    if (fresh.length > 0) {
      setCities([fresh[0].city]);
      setNiches(fresh.map((f) => f.industry).filter((v, i, arr) => arr.indexOf(v) === i));
    }
  };

  const handleDispatch = async () => {
    if (!isOwner) {
      onRequireAuth();
      return;
    }
    if (!cities.length || !niches.length || activeCredits === 0) return;
    setDispatching(true);
    try {
      await onDispatch({ cities, niches, max_results: maxResults });
    } finally {
      setDispatching(false);
    }
  };

  const handleAddTargetSubmit = (e: FormEvent) => {
    e.preventDefault();
    if (!isOwner) {
      onRequireAuth();
      return;
    }
    if (!newCity.trim() || !newIndustry.trim()) return;
    onAddTarget(newCity.trim(), newIndustry.trim());
    setNewCity("");
    setNewIndustry("");
    setAddingTarget(false);
  };

  const handleQuickQueueNiche = (nicheName: string) => {
    if (!isOwner) {
      onRequireAuth();
      return;
    }
    const targetCity = (cities[0] || queueCity || SUGGESTED_CITIES[0]).trim();
    if (!targetCity) return;
    onAddTarget(targetCity, nicheName);
  };

  return (
    <div className="view-stack">
      <section className="scrape-grid">
        <article className="panel launcher">
          <div className="panel-title">
            <div>
              <h2>Launch on-demand scrape</h2>
              <p>Adaptive page cursor · Auto-skips cooled-down markets</p>
            </div>
            <div className="launcher-actions">
              <button
                type="button"
                className="fresh-pick-btn"
                onClick={handlePickFreshTargets}
                title="Select unscraped or lowest-duplicate targets"
              >
                <Sparkles size={12} />
                Pick Fresh Targets
              </button>
              <span className="signal">{isOwner ? "Worker ready" : "Owner only"}</span>
            </div>
          </div>

          <label className="field-label">Cities</label>
          <div className="tag-input">
            {cities.map((city) => (
              <span key={city}>
                {city}
                <X size={12} onClick={() => setCities(cities.filter((x) => x !== city))} />
              </span>
            ))}
            <input
              value={cityInput}
              onChange={(e) => setCityInput(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  e.preventDefault();
                  addCity();
                }
              }}
              placeholder="e.g. Dallas, TX"
            />
            <button type="button" onClick={addCity}>
              Add
            </button>
          </div>

          <label className="field-label">Service niches</label>
          <div className="tag-input">
            {niches.map((niche) => (
              <span key={niche}>
                {niche}
                <X size={12} onClick={() => setNiches(niches.filter((x) => x !== niche))} />
              </span>
            ))}
            <input
              value={nicheInput}
              onChange={(e) => setNicheInput(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  e.preventDefault();
                  addNiche();
                }
              }}
              placeholder="e.g. Roofing"
            />
            <button type="button" onClick={() => addNiche()}>
              Add
            </button>
          </div>

          <div className="range-head">
            <label>Max results per query (1 credit fetches up to 20)</label>
            <strong className="mono">{maxResults}</strong>
          </div>
          <input
            type="range"
            min="5"
            max="20"
            value={maxResults}
            onChange={(e) => setMaxResults(Number(e.target.value))}
          />

          {preflightPairs.length > 0 && (
            <div className="preflight-box">
              <div className="preflight-head">
                <span>Pre-flight cursor &amp; duplicate guard</span>
                <span className="mono">
                  {activeCredits} active{skippedCredits > 0 ? ` · ${skippedCredits} skipped` : ""}
                </span>
              </div>
              <div className="preflight-list">
                {preflightPairs.map((pair) => (
                  <div className="preflight-row" key={pair.key}>
                    <span>
                      {pair.city} · {pair.niche}
                    </span>
                    <div className="preflight-badges">
                      <span className="page-chip">
                        {pair.health ? `Next: Page ${pair.pageNum}` : "New · Page 1"}
                      </span>
                      {pair.health && (
                        <span className={`health-pill ${pair.health.tone}`}>
                          {pair.health.label}
                          {pair.health.dupPct !== null ? ` (${pair.health.dupPct}% dup)` : ""}
                        </span>
                      )}
                    </div>
                  </div>
                ))}
              </div>
              {hasHighDupWarning && (
                <div className="preflight-warning">
                  <AlertTriangle size={13} />
                  <span>
                    {skippedCredits > 0
                      ? "Saturated pairs in cooldown will be auto-skipped to protect your SerpApi credits."
                      : "High duplicate rate detected on previous run. Consider picking a fresher niche below."}
                  </span>
                </div>
              )}
            </div>
          )}

          <div className="estimator">
            <div>
              <span>Estimated SerpApi cost</span>
              <strong>
                {activeCredits} {activeCredits === 1 ? "credit" : "credits"}
                {skippedCredits > 0 ? ` (${skippedCredits} saved)` : ""}
              </strong>
            </div>
            <p>
              Auto-advances saved page cursors · Free-first email waterfall · Hunter.io fallback only
            </p>
          </div>

          <button
            className="dispatch-button"
            disabled={dispatching || activeCredits === 0}
            onClick={handleDispatch}
          >
            {isOwner ? <Play size={16} fill="currentColor" /> : <LockKeyhole size={15} />}
            {dispatching
              ? "Dispatching GitHub Action..."
              : activeCredits === 0
                ? "All selected pairs cooled down — Pick Fresh Targets"
                : isOwner
                  ? "Dispatch GitHub Action"
                  : "Sign in as Owner to dispatch"}
          </button>
        </article>

        <article className="panel queue-card">
          <div className="panel-title">
            <div>
              <h2>Automated target queue</h2>
              <p>Daily 08:00 UTC schedule · Adaptive novelty &amp; yield ranking</p>
            </div>
            <button onClick={() => (isOwner ? setAddingTarget(!addingTarget) : onRequireAuth())}>
              <CirclePlus size={15} />
              Add target
            </button>
          </div>

          {addingTarget && (
            <form className="inline-target-form" onSubmit={handleAddTargetSubmit}>
              <input
                value={newCity}
                onChange={(e) => setNewCity(e.target.value)}
                list="suggested-cities-list"
                placeholder="City (e.g. Phoenix, AZ)"
                required
              />
              <input
                value={newIndustry}
                onChange={(e) => setNewIndustry(e.target.value)}
                list="evergreen-niches-list"
                placeholder="Industry (e.g. Roofing)"
                required
              />
              <button type="submit">Save</button>
            </form>
          )}

          <datalist id="suggested-cities-list">
            {SUGGESTED_CITIES.map((city) => (
              <option key={city} value={city} />
            ))}
          </datalist>
          <datalist id="evergreen-niches-list">
            {EVERGREEN_NICHES.map((item) => (
              <option key={item.name} value={item.name} />
            ))}
          </datalist>

          <div className="queue-table">
            <div className="queue-head">
              <span>Target</span>
              <span>Health &amp; yield</span>
              <span>Depth</span>
              <span>Last run</span>
              <span>Active</span>
            </div>
            {queue.map((row) => {
              const pageNum = Math.floor(row.next_page_offset / 20) + 1;
              const health = getTargetHealth(row);
              return (
                <div className="queue-row" key={row.id}>
                  <div>
                    <strong>{row.city}</strong>
                    <span>{row.industry}</span>
                  </div>
                  <div className="queue-health-cell">
                    <span className={`health-pill ${health.tone}`}>{health.label}</span>
                    {health.dupPct !== null && (
                      <small className="mono">{health.dupPct}% dupes</small>
                    )}
                    {health.isSaturated && onResetTarget && (
                      <button
                        type="button"
                        className="cooldown-reset-btn"
                        onClick={() => (isOwner ? onResetTarget(row.id) : onRequireAuth())}
                        title="Clear cooldown and re-enable target"
                      >
                        <RotateCcw size={10} />
                        Reset
                      </button>
                    )}
                  </div>
                  <span>
                    Page {pageNum} · {row.total_leads_found} found
                  </span>
                  <time>{formatLastRun(row.last_scraped_at)}</time>
                  <button
                    className={`toggle ${row.enabled ? "on" : ""}`}
                    onClick={() =>
                      isOwner ? onToggleTarget(row.id, !row.enabled) : onRequireAuth()
                    }
                    aria-label={`Toggle ${row.city} ${row.industry}`}
                  >
                    <i />
                  </button>
                </div>
              );
            })}
          </div>
        </article>
      </section>

      <article className="panel niche-bank-card">
        <div className="panel-title">
          <div>
            <h2>Evergreen Niches Bank ({EVERGREEN_NICHES.length} local B2B categories)</h2>
            <p>
              Curated from Evergreen Niches Sheet1 local service verticals · Consumer blog niches
              excluded
            </p>
          </div>
          <div className="niche-bank-controls">
            <label className="niche-city-select">
              <span>Queue city</span>
              <select
                value={queueCity}
                onChange={(e) => setQueueCity(e.target.value)}
                aria-label="Target city for quick queueing"
              >
                {SUGGESTED_CITIES.map((city) => (
                  <option key={city} value={city}>
                    {city}
                  </option>
                ))}
              </select>
            </label>
            <button
              type="button"
              className="niche-collapse-btn"
              onClick={() => setNicheBankOpen(!nicheBankOpen)}
            >
              {nicheBankOpen ? "Hide bank" : "Browse bank"}
            </button>
          </div>
        </div>

        {nicheBankOpen && (
          <div className="niche-bank-body">
            <div className="niche-bank-toolbar">
              <div className="filter-pills">
                {["All", ...NICHE_VERTICALS].map((vertical) => (
                  <button
                    key={vertical}
                    type="button"
                    className={selectedVertical === vertical ? "active" : ""}
                    onClick={() => setSelectedVertical(vertical)}
                  >
                    {vertical}
                  </button>
                ))}
              </div>
              <label className="niche-search-box">
                <Search size={13} />
                <input
                  value={nicheSearch}
                  onChange={(e) => setNicheSearch(e.target.value)}
                  placeholder="Filter niches (e.g. Roofing, Dentists, HVAC)..."
                />
              </label>
            </div>

            <div className="niche-grid">
              {filteredBankNiches.map((item) => {
                const alreadyInLauncher = niches.some(
                  (n) => n.toLowerCase() === item.name.toLowerCase(),
                );
                return (
                  <div className="niche-card" key={item.name}>
                    <div className="niche-card-meta">
                      <strong>{item.name}</strong>
                      <span>
                        {item.vertical}
                        <b className={`tier-badge ${item.ticket_tier.toLowerCase()}`}>
                          {item.ticket_tier}
                        </b>
                      </span>
                    </div>
                    <div className="niche-card-actions">
                      <button
                        type="button"
                        className={alreadyInLauncher ? "is-added" : ""}
                        onClick={() => addNiche(item.name)}
                        title="Add niche to on-demand launcher"
                      >
                        {alreadyInLauncher ? "Added" : "+ Launch"}
                      </button>
                      <button
                        type="button"
                        onClick={() => handleQuickQueueNiche(item.name)}
                        title={`Add ${cities[0] || queueCity} · ${item.name} to automated queue`}
                      >
                        + Queue
                      </button>
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        )}
      </article>

      <article className="panel jobs-card">
        <div className="panel-title">
          <div>
            <h2>Scrape job execution history</h2>
            <p>Latest worker runs and enrichment yield (Realtime enabled)</p>
          </div>
        </div>
        {jobs.length === 0 ? (
          <div className="empty-state">
            <strong>No scrape jobs yet</strong>
            Dispatch a manual run above or trigger the workflow in GitHub Actions.
          </div>
        ) : (
          <div className="jobs-table">
            <div className="jobs-head">
              <span>Job ID</span>
              <span>Trigger</span>
              <span>Status</span>
              <span>Targets</span>
              <span>Found / inserted / dupes / email</span>
              <span>Duration</span>
              <span />
            </div>
            {jobs.map((job) => (
              <div className="job-row" key={job.id}>
                <strong className="mono">{job.id.slice(0, 8).toUpperCase()}</strong>
                <span>{job.trigger_source}</span>
                <span className={`status-pill ${job.status.toLowerCase()}`}>
                  {job.status === "COMPLETED" && <Check size={11} />}
                  {job.status}
                </span>
                <span>
                  {(job.cities || []).join(", ") || "Queue"} ×{" "}
                  {(job.niches || []).join(", ") || "All"}
                </span>
                <span className="mono">
                  {job.leads_discovered} / {job.leads_inserted} / {job.leads_skipped_dup} /{" "}
                  {job.emails_found}
                </span>
                <time className="mono">{formatDuration(job.started_at, job.finished_at)}</time>
                <button
                  disabled={
                    !safeExternalUrl(job.github_run_url, {
                      httpsOnly: true,
                      allowedHosts: ["github.com"],
                    })
                  }
                  onClick={() => {
                    const safeUrl = safeExternalUrl(job.github_run_url, {
                      httpsOnly: true,
                      allowedHosts: ["github.com"],
                    });
                    if (safeUrl) {
                      window.open(safeUrl, "_blank", "noopener,noreferrer");
                    }
                  }}
                  title="Open GitHub Actions run logs"
                >
                  <ExternalLink size={14} />
                </button>
              </div>
            ))}
          </div>
        )}
      </article>
    </div>
  );
}
