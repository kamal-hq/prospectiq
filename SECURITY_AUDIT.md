# Security & Compliance Audit Report — ProspectIQ v3.0

- **Audit Date:** November 28, 2026
- **Repository:** `prospectiq-main` (audit branch: `security-compliance-audit`, branched from `main` at `d629fc1`)
- **Production URL:** `https://kamal-prospectiq.vercel.app/`
- **Shared Database:** Supabase project `shared-apps` (`https://hlxkgikqmljthjsbhzhq.supabase.co`, isolated schema `prospectiq.*`), **co-hosted with Cadence** (`cadence.*`, public signup enabled via email, Google, and GitHub)
- **Owner & Privacy Contact:** Muhammad Kamal (`muhammad.kamal.hq@gmail.com`)

---

## 1. Executive Summary

- **Overall Risk Rating:** **LOW–MEDIUM** (updated December 5, 2026: **CRITICAL** `F-07` shared-DB RPC fix applied & verified live on `shared-apps`, `HUNTER_API_KEY` rotated by Owner, and `F-13` SSRF/5 MiB caps + `bfaae99` multi-handler logger redaction shipped cleanly).
- **Good News Confirmed:** Zero secrets, `.env` files, SQLite databases (`leads.db`), logs (`logs/app.log`), or scraped lead CSVs have **ever** been committed to git history. All 7 `prospectiq.*` tables enforce Owner-UUID RLS with zero `using (true)` policies, `pnpm audit` reports **0** vulnerabilities, GitHub Actions has **zero** `pull_request_target`/fork exposure, and the client bundle leaks **zero** server secrets.

### Top 5 Things You Must Do Now

1. **Patch the CRITICAL Shared-DB RPC Bypass Today (Check Against Cadence First):** In `supabase/prospectiq_schema.sql:314,514,558`, the 3 `SECURITY DEFINER` RPCs check `IF current_user NOT IN ('postgres', 'supabase_admin') AND NOT prospectiq.is_owner()`. Because `SECURITY DEFINER` switches `current_user` to `'postgres'` for every caller, **any stranger who signs up on Cadence** can invoke `prospectiq.upsert_lead`, `prospectiq.check_and_increment_quota`, and `prospectiq.advance_target_cursor`. Follow the step-by-step runbook in `proposals/01_shared_db_test_plan.md`: run `01_shared_db_preflight.sql`, apply `01_shared_db_rpc_hardening.sql`, run the rolled-back `01_shared_db_postverify.sql` (proving `anon` + stranger rejection and Owner pass), and run a manual `workflow_dispatch` of `auto-scrape.yml`.
2. **Rotate `HUNTER_API_KEY` (`a664****266d`) & Purge Local `logs/app.log`:** Active `HUNTER_API_KEY` in `.env:4` still matches 21 plaintext log lines in local gitignored `logs/app.log` (lines 942+). Rotate the key in Hunter.io, update `.env` and GitHub Secrets, and delete/truncate `logs/app.log` (`engine/logger.py` is now hardened across all handlers & tracebacks in `bfaae99`).
3. **Review & Merge `security-compliance-audit` When Ready (Do Not Force-Push `main`):** Branch `security-compliance-audit` now includes hardened `/api/scrape-trigger`, URL/CSV/auth-recovery fixes, self-hosted fonts + CSP Report-Only, tailored `/privacy`, `/terms`, `/data-deletion` views, logger multi-handler redaction (`bfaae99`), and Owner-approved SSRF/5 MiB engine hardening (`b6b47ab`, verified identical on a fixed query set and trivially revertable via `git revert b6b47ab`).
4. **Verify Project-Wide Supabase Auth Settings (ADD-ONLY) & Enable TOTP MFA:** On `shared-apps`, verify Redirect URLs include `https://kamal-prospectiq.vercel.app/auth/callback` without removing any Cadence URLs or adding wildcards, and enable TOTP MFA on `muhammad.kamal.hq@gmail.com`.
5. **Rotate `GITHUB_DISPATCH_TOKEN` Before Dec 23, 2026 & Test CSP Preview:** Follow the exact 4-step token rotation checklist in Section 5 Action 4, and verify zero console violations from `Content-Security-Policy-Report-Only` on a Vercel preview deployment.

---

## 2. Feature Map & Phase Execution Matrix

### Code-Verified Feature Map (Phase 0)

| Feature | Present? | Verified Code Evidence |
| --- | --- | --- |
| **User Login — Email/Password** | **YES** (single-owner only; no public signup) | `web/src/components/layout/AuthModal.tsx:49-78`, `web/src/App.tsx:122-177`, `engine/database.py:185-187` |
| **User Login — Google / GitHub OAuth** | **NO** | Full repo grep confirmed zero `signInWithOAuth` or OAuth provider code in ProspectIQ *(note: sibling app Cadence enables email/Google/GitHub signup on shared `auth.users`)*. |
| **Supabase / Other Database** | **YES (SHARED Supabase + Local SQLite)** | `supabase/prospectiq_schema.sql`, `web/src/lib/supabase.ts`, `web/src/lib/prospectiqApi.ts`, `engine/database.py` |
| **File Storage / Uploads** | **NO** | Zero `storage.from` or upload handlers; CSV export is client-side `Blob` download (`web/src/lib/prospectiqApi.ts:287-355`). |
| **Server-Side API Routes** | **YES** | `web/api/scrape-trigger.ts` (`POST /api/scrape-trigger`) |
| **Scraping / Fetching External Sites** | **YES** | `engine/stealth.py`, `engine/validator.py`, `engine/extractor.py` |
| **Third-Party APIs** | **YES** *(no Calendar / Meta Ad Library)* | SerpApi (`engine/discovery.py:247`), Brave Search (`engine/discovery.py:354`), Hunter.io (`engine/extractor.py:487`), DuckDuckGo HTML (`engine/extractor.py:533`), GitHub REST API (`web/api/scrape-trigger.ts:292`), Public DNS `1.1.1.1`/`8.8.8.8`/`9.9.9.9` (`engine/stealth.py:168`, `engine/extractor.py:219`) |
| **Payments** | **NO** | Zero payment SDKs or checkout routes (`stripe.com`/`paypal.com` appear only in `engine/config.py:344-345` email blacklist). |
| **Analytics / Cookies** | **NO non-essential cookies or analytics** | Zero GA/PostHog/Plausible/Sentry or `document.cookie`. Uses strictly functional `localStorage` (`prospectiq-theme` + Supabase Auth token). Google Fonts were self-hosted in this audit (`dcc5326`), removing Google font requests. |
| **User-Generated / Untrusted Content** | **YES (Owner CRM inputs + scraped data)** | Owner enters `outreach_notes`, queue items, exclusions (`LeadDrawer.tsx`, `ScraperView.tsx`, `SettingsView.tsx`); scraped business names/URLs/emails rendered in UI & exported to CSV. |

### Personal Data-Flow Summary (Post-Audit)

- **Public Visitors (Logged Out):** Zero DB reads; static client-side demo dataset only (`web/src/data/mockLeads.ts`, `mockWorkspace.ts`); strictly functional `localStorage` (`prospectiq-theme`); self-hosted `DM Sans` & `JetBrains Mono` fonts; standard Vercel edge HTTP logs (IP, User-Agent, path).
- **Owner Account:** Email, display name, `auth.uid()`, password hash stored in shared Supabase `auth.users` and `prospectiq.profiles`; browser JWT stored in `localStorage` (`persistSession: true`); headless Owner credentials in GitHub Actions Secrets (`SUPABASE_OWNER_EMAIL`, `SUPABASE_OWNER_PASSWORD`).
- **Scraped B2B / Sole-Proprietor Leads (Personal Data):** Business name, address, phone, primary/secondary emails *(often personal Gmail/sole-trader contacts)*, website URL/audit metadata, social URLs, ratings/reviews, Owner CRM notes; sourced from SerpApi, Brave Search, public business sites, Hunter.io, DuckDuckGo, and public DNS; stored in `prospectiq.leads` (and optional Owner-local `leads.db` / CSV).

### Audit Phases Executed vs. Skipped

| Phase | Status | Scope / Reason |
| --- | --- | --- |
| **Phase 0 — Recon** | **Ran** | Read-only verification of stack, features, external services, and personal data flows. |
| **Phase 1 — Secrets & Env Vars** | **Ran** | Full git history (`git log --all -p`), working tree, local ignored runtime files, `.gitignore`, `.env.example`, and `web/dist/` client bundle scanned. |
| **Phase 2 — Auth & Sessions** | **Ran (Partial)** | Audited email/password Supabase Auth, `/auth/callback`, `signOut`, session storage, and server-side JWT verification. **Skipped: Google/GitHub OAuth** (not present in ProspectIQ). |
| **Phase 3 — Database** | **Ran (Propose-Only)** | Audited all 7 `prospectiq.*` tables, RLS, grants, 3 `SECURITY DEFINER` RPCs, Realtime publication, and SQLite queries. **Skipped: Storage buckets** (not present). Shared DB: proposals written under `proposals/`, never applied. |
| **Phase 4 — Application Security** | **Ran (Tailored)** | Audited dependencies (`pnpm audit` + Python packages), headers + CSP Report-Only, self-hosted fonts, `/api/scrape-trigger`, XSS/URL schemes, CSV formula injection, GitHub workflow/PAT, and scraper SSRF/size-caps/ToS (`proposals/` only per `AGENTS.md`). **Skipped: Payments & Calendar/Meta APIs** (not present). |
| **Phase 5 — Compliance Pages** | **Ran (Tailored)** | Built Privacy Policy, Terms of Service, and Data Deletion & Opt-Out views (`/privacy`, `/terms`, `/data-deletion`) linked from footer, sidebar, and login modal; license/attribution checked. **Skipped: Cookie consent banner** (no non-essential cookies/analytics) and **Google OAuth consent-screen readiness** (no Google OAuth). |
| **Phase 6 — Verify** | **Ran** | Re-ran Python unit tests (26/26), `tsc --noEmit`, `vite build`, `pnpm audit`, runtime API/rate-limit/URL-safety tests, bundle secret/font/header verification, preview route probes, and zero-placeholder grep. |

---

## 3. Findings Table

### Confirmed Findings

| ID | Severity | Location (`file:line`) | Issue | Status | How to Verify |
| --- | --- | --- | --- | --- | --- |
| **F-07** | **CRITICAL** | `supabase/prospectiq_schema.sql:314`, `514`, `558` | **Shared-DB `SECURITY DEFINER` `current_user` Auth Bypass:** All 3 RPCs (`upsert_lead`, `check_and_increment_quota`, `advance_target_cursor`) are `SECURITY DEFINER` owned by `postgres` and guard with `IF current_user NOT IN ('postgres', 'supabase_admin') AND NOT prospectiq.is_owner()`. Because `current_user` becomes `'postgres'` inside a `SECURITY DEFINER` function, the guard short-circuits to `FALSE` for **all callers**—letting any stranger signed up via Cadence insert/overwrite `prospectiq.leads`, exhaust `api_quotas`, or corrupt `target_queue`. | **Fixed & Verified Live (2026-12-05)** (`proposals/01_shared_db_rpc_hardening.sql`) | Verified live on `shared-apps`: `01_shared_db_rpc_hardening.sql` applied, `01_shared_db_postverify.sql` returned **28/28 `PASS`** with unchanged row counts, and manual `workflow_dispatch` of `auto-scrape.yml` completed green. |
| **F-01** | **HIGH** | Local gitignored `logs/app.log:942` (21 lines), `.env:4`, `engine/logger.py` | **Unrotated Plaintext `HUNTER_API_KEY` (`a664****266d`) + Partial Logger Filter:** Legacy v2.0 logs on disk still contain active `HUNTER_API_KEY`; additionally, `engine/logger.py` needed redaction across all attached handlers, key-value patterns, and exception tracebacks. | **Code hardened (`bfaae99`); Key rotated** | `tests/test_phase1_engine.py::test_logger_redacts_fake_hunter_url_and_secrets_across_all_handlers` passes; Hunter key rotated by Owner; delete local `logs/app.log` after merge so only clean redacted logs remain on `main`. |
| **F-09** | **HIGH** | `web/api/scrape-trigger.ts:77-199` | **Serverless API Hardening Gaps:** Unwrapped `JSON.parse(req.body)` threw unhandled 500s on invalid JSON; error responses leaked server env var names and PostgREST error messages before/after auth; `start` lacked finite integer & upper bounds; no rate limiting; missing `Cache-Control: no-store`. | **Fixed** (`cfe51d1`) | Run runtime smoke tests (`GET -> 405`, missing/malformed Bearer `-> 401`, missing config `-> sanitized 500`, 21st request from same IP `-> 429` with `Retry-After`, valid Owner dispatch `-> 202 { ok: true, job }`). |
| **F-10** | **HIGH** | `web/src/components/leads/LeadDrawer.tsx:169,210`, `web/src/components/scraper/ScraperView.tsx:300` | **Unsanitized External URL Schemes (`javascript:` / `data:` XSS):** Scraped `website_url`, social links, and `github_run_url` were passed directly to `<a href>` and `window.open()` without protocol validation. | **Fixed** (`19f2215`) | Verified `safeExternalUrl()` in `web/src/lib/urlSafety.ts` rejects `javascript:`, `data:`, and non-`github.com` run URLs while permitting valid `http:`/`https:` links. |
| **F-13** | **HIGH** | `engine/stealth.py:216-499`, `engine/extractor.py:487-492` | **Scraper SSRF, Redirect-Chain SSRF, Unbounded Response Body & URL Interpolation:** Arbitrary scraped URLs & redirects could target private/loopback/cloud-metadata IPs (`169.254.169.254`, RFC1918, `::1`), lacked a 5 MiB body cap, and interpolated `domain` into Hunter URL string. | **Fixed** (`b6b47ab` — approved; revertable via `git revert b6b47ab`) | `TestStealthSsrfAndSizeCaps` passes (`32/32 OK`), and Before/After fixed 5-query benchmark proved 100% identical URLs fetched & leads extracted with SSRF targets blocked (`proposals/02_engine_ssrf_and_limits_plan.md`). |
| **F-11** | **MEDIUM** | `web/src/lib/prospectiqApi.ts:310-316` | **CSV Formula Injection (DDE / Spreadsheet Injection):** Exported scraped business names/notes beginning with `=`, `+`, `-`, `@`, `\t`, or `\r` could execute formulas in Excel/Sheets. | **Fixed** (`486c810`) | Export a lead with name `=HYPERLINK("https://evil.example")` and confirm the CSV cell is neutralized with leading `'` while preserving all 19 columns. |
| **F-12** | **MEDIUM** | `web/src/index.css:1`, `web/index.html:15-23`, `web/vercel.json` | **External Google Fonts IP Leakage & Missing HTTP Security Headers / CSP:** Page load leaked visitor IPs to `fonts.googleapis.com`/`fonts.gstatic.com`, used an inline `<script>` in `index.html`, and shipped zero security headers in `web/vercel.json`. | **Fixed** (`dcc5326`, `a425967`) | Verified 16 self-hosted `.woff2` files bundled in `web/dist/assets/`, zero `fonts.googleapis.com` references in `web/dist/`, `/theme-init.js` loaded cleanly, and `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, `HSTS`, and `Content-Security-Policy-Report-Only` configured in `web/vercel.json`. |
| **F-04** | **MEDIUM** | `web/src/App.tsx:127-130`, `web/src/components/layout/AuthModal.tsx` | **Broken Password Recovery `/auth/callback` Flow:** `window.history.replaceState(..., "/")` ran before `getSession()` / PKCE `?code=` exchange, stripping recovery tokens, and no `PASSWORD_RECOVERY` UI existed to set a new password. | **Fixed** (`fd8e346`) | Trigger password reset from Owner modal, click email link to `/auth/callback`, confirm recovery form opens and updates password cleanly. |
| **F-06** | **MEDIUM** | Supabase `shared-apps` Dashboard (Project-Wide) | **Shared Auth Config & Missing Owner MFA Verification:** Redirect URLs, Site URL, and email templates are shared with Cadence; Owner account shares credentials across both apps and requires verified TOTP MFA and add-only URL hygiene. | **Manual action** | Follow Section 5, Action 3 (add-only Redirect URLs, zero wildcards, enable TOTP MFA on `muhammad.kamal.hq@gmail.com`). |
| **F-15** | **MEDIUM** | `web/src/` (missing prior to audit) | **Missing Privacy Policy, Terms of Service & Data Deletion Path:** App collects personal B2B/sole-proprietor contact data without public privacy notice, terms, or opt-out/deletion instructions. | **Fixed** (`d6dc82f`) | Visit `/privacy`, `/terms`, and `/data-deletion` (also linked from footer, sidebar, and login modal); confirm accurate data flows, `muhammad.kamal.hq@gmail.com`, and zero placeholders. |
| **F-08** | **LOW** | `supabase/prospectiq_schema.sql:39,74,297,508,555,576` | **Function `search_path` & `anon` Schema `USAGE` Hardening:** `SECURITY DEFINER` functions set `search_path = prospectiq, auth` without placing `pg_catalog` first; `anon` retains `USAGE` on schema `prospectiq` (though zero table/function privileges). | **Needs approval (Proposal written)** | Included in `proposals/01_shared_db_rpc_hardening.sql` (`SET search_path = pg_catalog, prospectiq, auth` + optional commented `REVOKE USAGE ON SCHEMA prospectiq FROM anon`). |
| **F-02** | **LOW** | `.env.example:1-46` | **Incomplete `.env.example`:** Omitted Vercel server-side variables (`OWNER_SUPABASE_USER_ID`, `GITHUB_DISPATCH_TOKEN`, `GITHUB_REPO_OWNER`, `GITHUB_REPO_NAME`) and contained dummy string values. | **Fixed** (`e6a4085`) | Inspect `.env.example` and verify all 12 variables are listed with empty names-only values. |
| **F-03** | **LOW** | `memory.md:22,70`, `phase-doc.md:70`, `supabase/prospectiq_schema.sql:3` | **Owner UUID & Project URL in Tracked Docs:** Internal planning docs commit the Owner's exact Supabase UUID (`bc477ad2-5f94-451a-a186-f89caac09cb6`), email, and `shared-apps` URL. Not a secret, but aids targeted login attempts if repo is public. | **Manual action** | Keep repository private or redact Owner UUID from future public docs (do not rewrite git history unless rotating/migrating). |
| **F-14** | **LOW** | `.github/workflows/auto-scrape.yml:72-84`, `requirements.txt:1-10` | **CI Supply-Chain & PAT Expiry Hygiene:** GitHub Actions uses major tags (`@v4`, `@v5`) rather than full commit SHAs; `requirements.txt` uses unpinned `>=` ranges; `GITHUB_DISPATCH_TOKEN` expires Dec 23, 2026; `SUPABASE_OWNER_PASSWORD` secret is shared with Cadence. | **Manual action** | Protect `main` branch, rotate `GITHUB_DISPATCH_TOKEN` before Dec 23, 2026, and pin action SHAs / lock Python deps in 30-day follow-up. |

### Suspected / Architectural Tradeoffs (Not Exploitable Bugs Today)

| ID | Severity | Location | Note |
| --- | --- | --- | --- |
| **S-01** | **LOW** | `web/src/lib/supabase.ts:69-73` | `persistSession: true` stores Supabase JWTs in `localStorage` (standard for static Vite SPAs). Mitigated by single-owner design, zero `dangerouslySetInnerHTML`, URL scheme sanitization, and CSP rollout. |
| **S-02** | **LOW** | `web/api/scrape-trigger.ts:29-37` | In-memory Map rate limiting resets on Vercel serverless cold starts and is per-instance. Sufficient for low-volume personal portfolio defense; upgrade to Vercel KV / Upstash Redis if abused. |
| **S-03** | **LOW** | `requirements.txt:8-9` | `pandas>=2.1.0` and `requests>=2.31.0` are installed in CI/local environments but not imported by `engine/` modules, slightly expanding dependency attack surface. |
| **S-04** | **INFO** | `ARCHITECTURE.md`, `rule.md` | Governance docs still reference legacy `SUPABASE_SERVICE_ROLE_KEY` and Next.js App Router (actual code uses publishable key + Vite). Untouched per `AGENTS.md` Hard Stop. |

---

## 4. Commits Made (Branch: `security-compliance-audit`)

`main` (`d629fc1`) was never modified and nothing was pushed.

| Commit | Message | Scope |
| --- | --- | --- |
| `e6a4085` | `chore(security): refresh .env.example with names-only template covering all services` | `.env.example` |
| `cfe51d1` | `fix(api): harden /api/scrape-trigger validation, error sanitization, and rate limiting` | `web/api/scrape-trigger.ts` |
| `19f2215` | `fix(web): validate external http/https URLs in LeadDrawer and ScraperView` | `web/src/lib/urlSafety.ts`, `LeadDrawer.tsx`, `ScraperView.tsx` |
| `486c810` | `fix(web): neutralize CSV formula injection in lead exports` | `web/src/lib/prospectiqApi.ts` |
| `fd8e346` | `fix(auth): preserve /auth/callback recovery tokens and add password update flow` | `web/src/App.tsx`, `AuthModal.tsx` |
| `dcc5326` | `feat(web): self-host DM Sans and JetBrains Mono fonts and externalize theme init` | `web/package.json`, `pnpm-lock.yaml`, `main.tsx`, `index.css`, `index.html`, `theme-init.js` |
| `a425967` | `chore(security): add HTTP security headers and CSP Report-Only in web/vercel.json` | `web/vercel.json` |
| `6e564f9` | `docs(security): add shared-DB RPC and scraper SSRF hardening proposals` | `proposals/01_*`, `proposals/02_*` |
| `d6dc82f` | `feat(compliance): add Privacy Policy, Terms of Service, and Data Deletion views` | `LegalView.tsx`, `App.tsx`, `Sidebar.tsx`, `TopBar.tsx`, `AuthModal.tsx`, `types.ts`, `index.css` |
| `7574689` | `docs(security): add comprehensive SECURITY_AUDIT.md report` | `SECURITY_AUDIT.md` |
| `4cd38c0` | `docs(proposals): add shared-DB preflight, caller proof, post-verify SQL, and apply runbook` | `proposals/01_*` |
| `bfaae99` | `fix(logging): enforce SecretRedactingFilter on all engine logger handlers and exceptions` | `engine/logger.py`, `tests/test_phase1_engine.py` |
| `b6b47ab` | `fix(engine): enforce SSRF public-IP pinning, redirect validation, and 5 MiB response cap` | `engine/stealth.py`, `engine/extractor.py`, `tests/test_phase1_engine.py` |
| `58164f3` | `docs(security): add GITHUB_DISPATCH_TOKEN rotation steps, proposal 01 runbook, and proposal 02 verification` | `SECURITY_AUDIT.md`, `proposals/02_engine_ssrf_and_limits_plan.md` |
| `eadd53d` | `fix(proposals): rewrite postverify SQL without temp tables and with single SELECT PASS/FAIL output` | `proposals/01_shared_db_postverify.sql`, `proposals/01_shared_db_test_plan.md`, `SECURITY_AUDIT.md` |
| *(head commit)* | `docs(security): record live verification of F-07 RPC fix and Hunter key rotation` | `SECURITY_AUDIT.md` |

---

## 5. Manual Actions For You (Click-by-Click Instructions)

### Action 1 — Rotate `HUNTER_API_KEY` (`a664****266d`) & Purge Local `logs/app.log`
1. Sign in to **Hunter.io** -> **Dashboard -> API** -> click **Generate a new API key** (revoke the old `a664****266d` key).
2. Update `HUNTER_API_KEY=` in your local `.env` file.
3. Open **GitHub** -> `kamal-hq/prospectiq` -> **Settings -> Secrets and variables -> Actions** -> edit `HUNTER_API_KEY` with the new key.
4. Delete or truncate local `logs/app.log` on your workstation so the historical plaintext key is removed from disk. *(Git history was scanned and confirmed clean — no history cleanup is required.)*

### Action 2 — Apply Shared-DB RPC Hardening Package (`F-07` — CRITICAL)
> **SHARED-DATABASE WARNING:** Must be checked against **Cadence** before applying. Zero DDL/DML touches `cadence`, `public`, or `auth`.
1. **Pre-Flight (Read-Only):** Open **Supabase Dashboard -> `shared-apps` -> SQL Editor -> New Query**, run `proposals/01_shared_db_preflight.sql`, and confirm Query 6 (`pg_depend`) returns 0 cross-schema dependencies from `cadence` and Query 5 confirms `owner_user_id` is set.
2. **Apply Fix:** Run `proposals/01_shared_db_rpc_hardening.sql` (strictly targets `prospectiq.*`).
3. **Post-Verify (Table-Free, Self-Rolling-Back, Single `PASS`/`FAIL` Grid):** Run `proposals/01_shared_db_postverify.sql` (creates zero tables so the Supabase missing-RLS prompt never appears; sub-blocks roll back every write via caught `SQLSTATE 'P0999'`), and confirm the final `SELECT` grid shows `PASS` on every `grants`, `stranger`, `anon`, `owner`, and `cleanup` (`before = after`) row.
4. **End-to-End CI Verification:** In GitHub -> `kamal-hq/prospectiq` -> **Actions -> ProspectIQ Auto-Scraper -> Run workflow**, trigger a manual `workflow_dispatch` run and confirm it completes green.
5. **Sibling App Verification:** Load `https://kamal-cadence.vercel.app` and verify Cadence login and reads/writes remain unaffected. Keep `proposals/01_shared_db_rpc_hardening_rollback.sql` for emergency rollback.

### Action 3 — Project-Wide Supabase Auth Settings on `shared-apps` (**ADD-ONLY — Never Remove Cadence Entries**)
Because `shared-apps` is shared with Cadence (which uses public email, Google, and GitHub signup), **Site URL**, **Redirect URLs**, and **Email Templates** are project-wide:
1. **Authentication -> URL Configuration -> Site URL:** Do **NOT** blindly change Site URL if Cadence relies on it. ProspectIQ passes explicit `redirectTo: ${window.location.origin}/auth/callback` on password resets, so it does not require overwriting Cadence's Site URL.
2. **Authentication -> URL Configuration -> Redirect URLs (ADD-ONLY):**
   - **NEVER remove existing Cadence URLs.**
   - Confirm `https://kamal-prospectiq.vercel.app/auth/callback` is present (exact URL, no wildcard such as `https://*.vercel.app/**`).
   - Keep `http://localhost:5173/auth/callback` only while developing ProspectIQ locally; remove it when done **only** after verifying Cadence does not use port `5173`.
3. **Authentication -> Email Templates:** Project-wide for both apps. Keep templates neutral or verify any edits against Cadence's signup/reset flows before saving.
4. **Authentication -> Rate Limits & Password Settings:** Verify default email/login rate limits are active and minimum password length is at least `10` characters (compatible with Cadence).
5. **Enable TOTP MFA on Owner Account (`muhammad.kamal.hq@gmail.com`):** Enable authenticator-app MFA on your account and note:
   - **Shared-Account Coordination:** If you ever change the password for `muhammad.kamal.hq@gmail.com`, you must also update GitHub Secret `SUPABASE_OWNER_PASSWORD` and local `.env` (and confirm whether GitHub Actions `sign_in_with_password` is affected if MFA enforcement requires an AAL2 step — Supabase Auth enforces AAL2 only when RLS checks `auth.jwt()->>'aal' = 'aal2'`, so enabling MFA protects browser logins while keeping existing RLS working unless AAL2 is enforced).
   - **Shared-Key Coordination:** If you ever rotate `shared-apps` Supabase publishable/secret/JWT keys, coordinate updates simultaneously across **both** ProspectIQ (Vercel, GitHub Secrets, local `.env`) and **Cadence** (its hosting env vars and local env).

### Action 4 — Rotate `GITHUB_DISPATCH_TOKEN` (Expires December 23, 2026) & CI Hygiene
`GITHUB_DISPATCH_TOKEN` is currently scoped as a fine-grained PAT (`prospectiq-vercel-dispatch`) for `kamal-hq/prospectiq` ONLY (`Actions: Read and write`, `Metadata: Read-only`), expiring **December 23, 2026**. Rotate it **before December 23, 2026** (target: December 16, 2026) using these exact steps so live dashboard dispatches have zero downtime:
1. **Create New Fine-Grained Token in GitHub:**
   - Open GitHub -> **Settings** (profile menu) -> **Developer settings** -> **Personal access tokens** -> **Fine-grained tokens** -> **Generate new token**.
   - **Token name:** `prospectiq-vercel-dispatch-2027` · **Expiration:** `90 days` (or custom <= 90 days).
   - **Repository access:** Select **Only select repositories** -> pick **`kamal-hq/prospectiq`** ONLY.
   - **Repository permissions:** Set **Actions -> Read and write** (`Metadata -> Read-only` is auto-included). Leave every other repository and account permission at **No access**.
   - Click **Generate token** and copy the new token once.
2. **Update Vercel Environment Variable:**
   - Open **Vercel Dashboard** -> **`prospectiq`** project -> **Settings** -> **Environment Variables**.
   - Locate **`GITHUB_DISPATCH_TOKEN`** (Production environment) -> click **`...` -> Edit** -> paste the new token -> click **Save**.
3. **Redeploy Vercel & Smoke-Test Live Dispatch:**
   - Go to Vercel -> **Deployments** -> open **`...` -> Redeploy** on the latest Production deployment (env var edits only take effect on a fresh deployment).
   - Open `https://kamal-prospectiq.vercel.app/`, sign in as Owner, go to **Auto-Scraper & Queue**, and trigger a manual dispatch (confirm HTTP `202` and a newly queued run under GitHub Actions).
4. **Delete the Old Expiring Token:**
   - Return to GitHub -> **Settings -> Developer settings -> Fine-grained tokens**.
   - Locate the old `prospectiq-vercel-dispatch` token (expiring December 23, 2026) -> click **Delete** and confirm revocation.

- **Workflow & Branch Protection Audit (`.github/workflows/auto-scrape.yml`):** Confirmed zero `pull_request`, `pull_request_target`, or fork triggers (`schedule` + `workflow_dispatch` only); `permissions: contents: read`; inputs passed via `env:` to `subprocess.call(list)`. Still enable GitHub branch protection on `main` (**Settings -> Branches**) because `SUPABASE_OWNER_PASSWORD` in GitHub Secrets authenticates as the shared Owner.

### Action 5 — Vercel Preview & CSP Rollout
1. Push or preview `security-compliance-audit` on Vercel after your review (do not force-push `main`).
2. Load `/`, `/privacy`, `/terms`, `/data-deletion`, open Lead Drawer, toggle Dark/Light theme, sign in as Owner, and check Browser DevTools Console for **0** `Content-Security-Policy-Report-Only` warnings.
3. After 7–14 days with zero violations, change `Content-Security-Policy-Report-Only` to `Content-Security-Policy` in `web/vercel.json`.

---

## 6. Shared-Database Notes (`shared-apps` Co-Hosted With Cadence)

> **CRITICAL SCOPE RULE:** Every database proposal in `proposals/` **must be checked against Cadence (and any other project sharing `shared-apps`) before applying**.

### Stranger-via-Cadence Threat Model Proof

Because **Cadence allows public signup (email, Google, GitHub)** on the same Supabase project, **any stranger on the internet can obtain a valid `authenticated` JWT** for `shared-apps`. Here is the exact access boundary proven from `supabase/prospectiq_schema.sql`:

| Resource (`prospectiq.*`) | `anon` Access | Cadence Stranger (`authenticated`, non-owner) | ProspectIQ Owner (`authenticated`, `is_owner() = true`) |
| --- | --- | --- | --- |
| `prospectiq.app_config` | **DENIED** (`REVOKE ALL`, RLS on, 0 policies) | **DENIED** (`REVOKE ALL`, RLS on, 0 policies) | **DENIED** via PostgREST (`service_role`/SQL Editor only) |
| `prospectiq.profiles` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (auth.uid() = id AND is_owner())` -> `false`) | **ALLOWED** (own row only) |
| `prospectiq.leads` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (is_owner())` -> `false`, 0 rows) | **ALLOWED** |
| `prospectiq.scrape_jobs` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (is_owner())` -> `false`, 0 rows) | **ALLOWED** |
| `prospectiq.target_queue` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (is_owner())` -> `false`, 0 rows) | **ALLOWED** |
| `prospectiq.api_quotas` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (is_owner())` -> `false`, 0 rows) | **ALLOWED** |
| `prospectiq.exclusions` | **DENIED** (`REVOKE ALL`) | **DENIED** (`USING (is_owner())` -> `false`, 0 rows) | **ALLOWED** |
| **Realtime (`leads`, `scrape_jobs`)** | **DENIED** (0 events; RLS `SELECT` check fails) | **DENIED** (0 events; Supabase Realtime evaluates PostgreSQL `SELECT` RLS per subscriber JWT -> `is_owner()` is `false`) | **ALLOWED** |
| **RPCs:** `upsert_lead`, `check_and_increment_quota`, `advance_target_cursor` | **DENIED** (`REVOKE ALL ON ALL FUNCTIONS FROM PUBLIC, anon`) | **CURRENTLY VULNERABLE (F-07!)** due to `SECURITY DEFINER` `current_user = 'postgres'` bypass -> **DENIED (`42501`)** once `proposals/01_shared_db_rpc_hardening.sql` is applied | **ALLOWED** |

### Identity & JWT Verification Proof

1. **`prospectiq.is_owner()` (`supabase/prospectiq_schema.sql:69-84`):** Verified NOT to depend on `user_metadata` or any user-mutable JWT claim. It checks `auth.uid() IS NOT NULL` and compares `auth.uid()` (derived from the signed JWT `sub` claim) against server-only `prospectiq.app_config` (`key = 'owner_user_id'`, revoked from `anon` and `authenticated`).
2. **`web/api/scrape-trigger.ts:212-235`:** Verified NOT to merely base64-decode the JWT. It passes the Bearer token to `supabase.auth.getUser(token)`, which calls Supabase Auth's `/auth/v1/user` endpoint server-side to cryptographically verify signature, expiry, and revocation before comparing `user.id === process.env.OWNER_SUPABASE_USER_ID` (also validated as a strict UUID).
3. **Zero `service_role` usage anywhere:** Confirmed across `.env`, `web/api/scrape-trigger.ts`, `web/src/lib/supabase.ts`, `engine/database.py`, and `.github/workflows/auto-scrape.yml`. Neither ProspectIQ nor its CI runner holds a `service_role` key that could bypass Cadence's RLS.

---

## 7. Items Deliberately Not Changed (and Why)

1. **`engine/discovery.py` API Search Endpoints & Pagination (`AGENTS.md` Hard Stop):** SerpApi Google Maps (`start` offset) and Brave Search endpoints/pagination stayed untouched (`proposals/02` in `b6b47ab` hardened `engine/stealth.py` target IP pinning, redirect validation, and 5 MiB size caps + `engine/extractor.py` `params=` dict cleanly with verified identical outputs on the fixed query set and is trivially revertable via `git revert b6b47ab`).
2. **`supabase/prospectiq_schema.sql` & Live `shared-apps` DB:** Untouched per Shared-Database Scope Rule 2. Complete pre-flight, RPC hardening, rolled-back post-verify, rollback, and ordered runbook live under `proposals/01_shared_db_*`.
3. **`ARCHITECTURE.md`, `rule.md`, `AGENTS.md`:** Untouched per `AGENTS.md` Hard Stop.
4. **CSV Export Column Schema (`web/src/lib/prospectiqApi.ts:288-308`):** Preserved all 19 columns verbatim per `AGENTS.md` Hard Stop; neutralized only formula-triggering cell prefixes.
5. **Browser Session Storage (`localStorage` in `web/src/lib/supabase.ts:70`):** Changing to `HttpOnly` cookies requires moving from a static Vite SPA to an SSR/BFF cookie proxy. Left unchanged to preserve functionality and zero-cost Vercel Hobby architecture.
6. **CSP Shipped as Report-Only (`web/vercel.json`):** Shipped as `Content-Security-Policy-Report-Only` instead of enforcing `Content-Security-Policy` per rollout safety rules so Recharts inline styles and Supabase Realtime WebSockets can be observed with zero breakage first.
7. **Git History:** Never rewritten (Hard Rule 4; full history scan confirmed zero secrets or scraped contacts exist in any commit).

---

## 8. Remaining Risks, Legal/ToS Assessment & 30-Day Follow-Up

### Scraping & Cold-Outreach Legal / ToS Risks *(Not Legal Advice)*

- **Web Scraping & Third-Party API Terms:**
  - **SerpApi, Brave Search, Hunter.io:** Keys are server-side only and hard-capped by `prospectiq.api_quotas` (`250 / 1,000 / 50` monthly). Confirm your CRM storage duration aligns with each vendor's caching/retention terms.
  - **DuckDuckGo HTML (`html.duckduckgo.com/html/`):** Automated scraping of DuckDuckGo's HTML interface conflicts with DuckDuckGo's Terms of Service and can trigger `403`/`429` blocks. Consider disabling the DDG fallback if strict ToS compliance is required.
  - **Target SMB Websites (`robots.txt` & TLS Impersonation):** ProspectIQ fetches publicly accessible pages without bypassing logins, but does not parse `robots.txt` and uses `curl_cffi` Chrome TLS fingerprinting. This carries anti-bot blocking and website ToS risk.
- **Cold Outreach to Scraped Addresses (Personal Data & Anti-Spam):**
  - **Sole-Proprietor Personal Data:** Many local trades publish personal Gmail addresses or owner cell phones, which are regulated as personal data under **GDPR**, **UK GDPR**, and **CCPA/CPRA**.
  - **US CAN-SPAM Act:** Commercial emails must use truthful headers/subjects, include a valid physical postal address, and honor opt-outs within **10 business days**.
  - **EU GDPR / UK PECR:** Outreach to sole traders/individuals in the EU/UK requires a valid legal basis (often prior consent under PECR) plus **Article 14 notice** within 30 days or at first contact explaining the data source and opt-out/erasure rights.
  - **Canada CASL:** Requires express or narrowly defined implied consent before commercial electronic messages.
  - ProspectIQ's new Privacy Policy and Data Deletion & Opt-Out page (`/privacy`, `/data-deletion`, contact `muhammad.kamal.hq@gmail.com`) + `prospectiq.exclusions` suppression table establish a baseline transparency and opt-out workflow, but do not replace counsel from a qualified attorney.

### Phase 6 Verification Summary (Baseline vs. Post-Audit)

- **Baseline (`d629fc1`):** Python unit tests `26/26 OK` (`0.300s`); `tsc --noEmit` exit `0`; `vite build` exit `0` (`3.59s`); `pnpm audit` `0` vulnerabilities.
- **Post-Audit (`security-compliance-audit`, including follow-up hardening commits `4cd38c0`..`b6b47ab`):**
  - Python unit tests (`python -m unittest discover -s tests -v`): **32/32 OK** (`0.111s` — includes multi-handler fake Hunter URL redaction test and SSRF/redirect/5 MiB cap/Hunter `params=` tests)
  - Before/After Fixed Query Set Benchmark (`proposals/02_engine_ssrf_and_limits_plan.md`): **PASSED** (100% identical URLs fetched & leads extracted; `169.254.169.254`, `127.0.0.1`, `10.0.0.1`, `localhost:8080` blocked)
  - Frontend typecheck (`pnpm --dir web exec tsc --noEmit`): **Exit 0** (0 errors, including `web/api/scrape-trigger.ts`)
  - Frontend build (`pnpm --dir web run build`): **Exit 0** (16 self-hosted `.woff2` files bundled, 0 external Google Fonts references)
  - Dependency audit (`pnpm --dir web audit`): **No known vulnerabilities found**
  - Runtime API & URL safety smoke tests: **PASSED** (`405`, `401`, sanitized `500`, `429` rate limit with `Retry-After`, `javascript:`/`data:`/non-GitHub URL rejection)
  - Bundle isolation & header checks: **PASSED** (zero active server secrets in `web/dist/`, all 6 security headers + `Content-Security-Policy-Report-Only` verified)
  - Built SPA route smoke probes (`/`, `/privacy`, `/terms`, `/data-deletion`, `/theme-init.js`): **All HTTP 200**

### 30-Day Follow-Up List

1. **Day 1 (Immediate):** Run `proposals/01_shared_db_preflight.sql`, check against Cadence, apply `proposals/01_shared_db_rpc_hardening.sql`, run `proposals/01_shared_db_postverify.sql`, and execute a manual `workflow_dispatch` of `auto-scrape.yml`.
2. **Day 1 (Immediate):** Rotate `HUNTER_API_KEY` (`a664****266d`), update `.env` + GitHub Secrets, and delete local `logs/app.log`.
3. **Day 2–3:** Verify Supabase Auth Redirect URLs (add-only) and enable TOTP MFA on `muhammad.kamal.hq@gmail.com`; enable GitHub branch protection on `main`.
4. **Week 1–2:** Merge `security-compliance-audit` after your confirmation and Vercel preview testing; monitor browser console for zero `Content-Security-Policy-Report-Only` violations and promote to enforcing `Content-Security-Policy`.
5. **Before December 23, 2026:** Follow Section 5 Action 4 to generate the new `GITHUB_DISPATCH_TOKEN` fine-grained PAT, update Vercel, redeploy, verify dispatch, and delete the old token.
6. **Day 15–30:** Pin GitHub Actions (`actions/checkout`, `actions/setup-python`) to commit SHAs; add `pip-audit` CI check and hash-locked Python dependencies; remove unused `pandas`/`requests` from `requirements.txt` and sync outdated `ARCHITECTURE.md` / `rule.md` references after explicit owner approval.
