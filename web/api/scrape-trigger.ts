import { createClient } from "@supabase/supabase-js";

interface ApiRequest {
  method?: string;
  headers: Record<string, string | string[] | undefined>;
  body?: unknown;
}

interface ApiResponse {
  status: (code: number) => ApiResponse;
  json: (payload: unknown) => void;
  setHeader: (name: string, value: string) => void;
}

interface TriggerBody {
  cities?: unknown;
  niches?: unknown;
  max_results?: unknown;
  start?: unknown;
  mode?: unknown;
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const JWT_SHAPE_REGEX = /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
const CONTROL_CHARS_REGEX = /[\u0000-\u001F\u007F]/;

// Best-effort in-memory sliding-window rate limiters (per serverless instance)
const IP_WINDOW_MS = 60_000;
const IP_MAX_REQUESTS = 20;
const OWNER_WINDOW_MS = 5 * 60_000;
const OWNER_MAX_DISPATCHES = 6;
const MAX_TRACKED_KEYS = 500;

const ipHits = new Map<string, number[]>();
const ownerHits = new Map<string, number[]>();

function checkRateLimit(
  store: Map<string, number[]>,
  key: string,
  windowMs: number,
  maxCount: number,
): { allowed: boolean; retryAfterSec: number } {
  const now = Date.now();
  const cutoff = now - windowMs;
  const recent = (store.get(key) ?? []).filter((ts) => ts > cutoff);

  if (recent.length >= maxCount) {
    const oldest = recent[0] ?? now;
    const retryAfterSec = Math.max(1, Math.ceil((oldest + windowMs - now) / 1000));
    store.set(key, recent);
    return { allowed: false, retryAfterSec };
  }

  recent.push(now);
  store.set(key, recent);

  // Prevent unbounded memory growth across long-lived warm instances
  if (store.size > MAX_TRACKED_KEYS) {
    for (const [k, timestamps] of store.entries()) {
      const valid = timestamps.filter((ts) => ts > cutoff);
      if (valid.length === 0) {
        store.delete(k);
      }
    }
  }

  return { allowed: true, retryAfterSec: 0 };
}

function getHeader(req: ApiRequest, name: string): string {
  const raw = req.headers[name] ?? req.headers[name.toLowerCase()];
  if (Array.isArray(raw)) return raw[0] ?? "";
  return typeof raw === "string" ? raw : "";
}

function getClientIp(req: ApiRequest): string {
  const forwarded = getHeader(req, "x-forwarded-for");
  if (forwarded) {
    const first = forwarded.split(",")[0]?.trim();
    if (first) return first;
  }
  const realIp = getHeader(req, "x-real-ip").trim();
  return realIp || "unknown";
}

function parseStringArray(value: unknown, maxItems = 6): string[] {
  if (!Array.isArray(value)) return [];
  const seen = new Set<string>();
  const cleaned: string[] = [];
  for (const item of value) {
    if (typeof item !== "string") continue;
    const trimmed = item.trim();
    if (!trimmed || trimmed.length > 80 || CONTROL_CHARS_REGEX.test(trimmed)) {
      continue;
    }
    const key = trimmed.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    cleaned.push(trimmed);
    if (cleaned.length >= maxItems) break;
  }
  return cleaned;
}

function parseBoundedInt(
  value: unknown,
  fallback: number,
  min: number,
  max: number,
): number | null {
  if (value === undefined || value === null || value === "") {
    return fallback;
  }
  const num = typeof value === "number" ? value : Number(value);
  if (!Number.isFinite(num)) {
    return null;
  }
  const floored = Math.floor(num);
  return Math.min(max, Math.max(min, floored));
}

function parseRequestBody(rawBody: unknown): TriggerBody | null {
  if (rawBody === undefined || rawBody === null) {
    return {};
  }
  if (typeof rawBody === "string") {
    if (rawBody.length > 16_384) {
      return null;
    }
    try {
      const parsed: unknown = JSON.parse(rawBody);
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        return parsed as TriggerBody;
      }
      return null;
    } catch {
      return null;
    }
  }
  if (typeof rawBody === "object" && !Array.isArray(rawBody)) {
    return rawBody as TriggerBody;
  }
  return null;
}

/**
 * Vercel Serverless Route: POST /api/scrape-trigger
 *
 * Shared-Supabase Security Contract (ZERO `service_role` key!):
 *   1. Uses ONLY the publishable key (`NEXT_PUBLIC_SUPABASE_ANON_KEY`) + caller's Bearer JWT.
 *   2. Verifies JWT signature, expiry, and revocation server-side via `supabase.auth.getUser(token)`
 *      before checking `user.id === process.env.OWNER_SUPABASE_USER_ID`.
 *   3. Inserts `QUEUED` row into `prospectiq.scrape_jobs` under the Owner's JWT (RLS enforced).
 *   4. Dispatches `.github/workflows/auto-scrape.yml` via server-only `GITHUB_DISPATCH_TOKEN`.
 */
export default async function handler(req: ApiRequest, res: ApiResponse): Promise<void> {
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "no-store");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Referrer-Policy", "no-referrer");

  if (req.method !== "POST") {
    res.setHeader("Allow", "POST");
    res.status(405).json({ error: "Method not allowed. Use POST." });
    return;
  }

  // 0. Per-IP pre-auth rate limit to deter unauthenticated brute-force / DoS
  const clientIp = getClientIp(req);
  const ipLimit = checkRateLimit(ipHits, clientIp, IP_WINDOW_MS, IP_MAX_REQUESTS);
  if (!ipLimit.allowed) {
    res.setHeader("Retry-After", String(ipLimit.retryAfterSec));
    res.status(429).json({
      error: "Too many requests. Please wait before trying again.",
    });
    return;
  }

  // 1. Extract & structurally validate Bearer JWT before touching server config or upstream APIs
  const authHeader = getHeader(req, "authorization");
  const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  if (!token || token.length > 4096 || !JWT_SHAPE_REGEX.test(token)) {
    res.status(401).json({ error: "Authentication required." });
    return;
  }

  const supabaseUrl = (
    process.env.NEXT_PUBLIC_SUPABASE_URL ||
    process.env.VITE_SUPABASE_URL ||
    process.env.SUPABASE_URL ||
    ""
  ).trim();
  const supabaseAnonKey = (
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
    process.env.VITE_SUPABASE_ANON_KEY ||
    process.env.SUPABASE_ANON_KEY ||
    ""
  ).trim();
  const supabaseSchema = (
    process.env.NEXT_PUBLIC_SUPABASE_SCHEMA ||
    process.env.VITE_SUPABASE_SCHEMA ||
    process.env.SUPABASE_SCHEMA ||
    "prospectiq"
  ).trim();
  const ownerUserId = (process.env.OWNER_SUPABASE_USER_ID || "").trim();
  const githubToken = (process.env.GITHUB_DISPATCH_TOKEN || "").trim();
  const githubOwner = (process.env.GITHUB_REPO_OWNER || "kamal-hq").trim();
  const githubRepo = (process.env.GITHUB_REPO_NAME || "prospectiq").trim();

  if (
    !supabaseUrl ||
    !supabaseAnonKey ||
    !UUID_REGEX.test(ownerUserId) ||
    !githubToken ||
    !/^[A-Za-z0-9_.-]+$/.test(githubOwner) ||
    !/^[A-Za-z0-9_.-]+$/.test(githubRepo)
  ) {
    console.error("[scrape-trigger] Server environment variables are incomplete or malformed.");
    res.status(500).json({
      error: "Scrape dispatch service is not configured. Contact the workspace administrator.",
    });
    return;
  }

  // 2. Cryptographically verify JWT signature, expiry, and revocation via Supabase Auth server
  const supabase = createClient(supabaseUrl, supabaseAnonKey, {
    db: { schema: supabaseSchema as "public" },
    global: {
      headers: {
        Authorization: `Bearer ${token}`,
      },
    },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser(token);

  if (authError || !user) {
    res.status(401).json({ error: "Invalid or expired Supabase session." });
    return;
  }

  if (user.id !== ownerUserId) {
    res.status(403).json({
      error: "Forbidden: only the ProspectIQ Owner account can dispatch live scrapes.",
    });
    return;
  }

  // 3. Per-Owner dispatch rate limit to protect third-party SerpApi/Brave/Hunter quotas
  const ownerLimit = checkRateLimit(
    ownerHits,
    user.id,
    OWNER_WINDOW_MS,
    OWNER_MAX_DISPATCHES,
  );
  if (!ownerLimit.allowed) {
    res.setHeader("Retry-After", String(ownerLimit.retryAfterSec));
    res.status(429).json({
      error: "Scrape dispatch rate limit reached. Please wait a few minutes before dispatching another run.",
    });
    return;
  }

  // 4. Safely parse & strictly bound request payload
  const body = parseRequestBody(req.body);
  if (!body) {
    res.status(400).json({ error: "Invalid JSON request body." });
    return;
  }

  const cities = parseStringArray(body.cities, 6);
  const niches = parseStringArray(body.niches, 6);
  const maxResults = parseBoundedInt(body.max_results, 20, 1, 20);
  const hasExplicitStart =
    body.start !== undefined && body.start !== null && body.start !== "";
  const parsedStart = hasExplicitStart
    ? parseBoundedInt(body.start, 0, 0, 400)
    : null;
  const startInput = hasExplicitStart && parsedStart !== null ? String(parsedStart) : "auto";

  if (
    body.mode !== undefined &&
    body.mode !== "live" &&
    body.mode !== "mock"
  ) {
    res.status(400).json({ error: "Invalid mode. Allowed values are 'live' or 'mock'." });
    return;
  }
  const mode = body.mode === "mock" ? "mock" : "live";

  if (!cities.length || !niches.length) {
    res.status(400).json({ error: "Select at least one city and one industry niche." });
    return;
  }

  if (maxResults === null || (hasExplicitStart && parsedStart === null)) {
    res.status(400).json({ error: "Invalid numeric parameters for max_results or start." });
    return;
  }

  // 5. Create QUEUED job row in `prospectiq.scrape_jobs` using Owner's RLS-checked JWT
  const { data: createdJob, error: insertError } = await supabase
    .from("scrape_jobs")
    .insert({
      trigger_source: "MANUAL_UI",
      status: "QUEUED",
      cities,
      niches,
      max_results_per_query: maxResults,
    })
    .select("*")
    .single();

  if (insertError || !createdJob) {
    console.error("[scrape-trigger] Failed inserting scrape_jobs row:", insertError?.code ?? "unknown");
    res.status(500).json({
      error: "Failed to queue scrape job. Please verify database permissions and try again.",
    });
    return;
  }

  // 6. Dispatch GitHub Actions workflow (`auto-scrape.yml`)
  const dispatchUrl = `https://api.github.com/repos/${encodeURIComponent(githubOwner)}/${encodeURIComponent(githubRepo)}/actions/workflows/auto-scrape.yml/dispatches`;

  let ghResp: Response;
  try {
    ghResp = await fetch(dispatchUrl, {
      method: "POST",
      headers: {
        Accept: "application/vnd.github+json",
        Authorization: `Bearer ${githubToken}`,
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        ref: "main",
        inputs: {
          mode,
          cities: JSON.stringify(cities),
          niches: JSON.stringify(niches),
          max_results: String(maxResults),
          start: startInput,
          job_id: String(createdJob.id),
          trigger_source: "MANUAL_UI",
        },
      }),
    });
  } catch (err) {
    console.error("[scrape-trigger] Network failure calling GitHub dispatch API:", err instanceof Error ? err.message : "unknown");
    await supabase
      .from("scrape_jobs")
      .update({
        status: "FAILED",
        error_summary: "GitHub Actions dispatch request failed due to a network error.",
        finished_at: new Date().toISOString(),
      })
      .eq("id", createdJob.id);

    res.status(502).json({
      error: "Could not reach GitHub Actions dispatch service. Please try again shortly.",
    });
    return;
  }

  if (!ghResp.ok) {
    const ghErrorText = await ghResp.text().catch(() => "");
    console.error(`[scrape-trigger] GitHub dispatch rejected with HTTP ${ghResp.status}`);
    await supabase
      .from("scrape_jobs")
      .update({
        status: "FAILED",
        error_summary: `GitHub dispatch failed (HTTP ${ghResp.status}): ${ghErrorText.slice(0, 200)}`,
        finished_at: new Date().toISOString(),
      })
      .eq("id", createdJob.id);

    res.status(502).json({
      error: `GitHub Actions dispatch rejected (HTTP ${ghResp.status}). Verify workflow dispatch credentials.`,
    });
    return;
  }

  res.status(202).json({ ok: true, job: createdJob });
}
