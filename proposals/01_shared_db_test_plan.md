# Shared-Database RPC Hardening Runbook & Test Plan (`proposals/01`)

> **SHARED-DATABASE WARNING:** `shared-apps` (`https://hlxkgikqmljthjsbhzhq.supabase.co`) is co-hosted with **Cadence**, which allows public user signup (email, Google, and GitHub). Every SQL change in `proposals/01_shared_db_rpc_hardening.sql` **must be checked against Cadence before applying**.
>
> **Cadence Isolation Guarantee:** `proposals/01_shared_db_preflight.sql` is strictly read-only, and `proposals/01_shared_db_rpc_hardening.sql`, `proposals/01_shared_db_postverify.sql`, and `proposals/01_shared_db_rpc_hardening_rollback.sql` touch **ONLY schema `prospectiq.*`** — zero objects in `cadence`, `public`, or `auth` are created, altered, or dropped.

---

## 1. Caller Identity Audit & Proof (Code-Verified)

ProspectIQ uses **publishable key + Owner email/password JWT login** (`role = 'authenticated'`, `sub = owner_user_id`) — **never `service_role`**:

| RPC in `prospectiq.*` | Current Callers (Verified in Repo) | Auth Identity Used Today | Frontend Calls It? | Will Existing Callers Still Pass After `01_shared_db_rpc_hardening.sql`? |
| --- | --- | --- | --- | --- |
| `prospectiq.upsert_lead(JSONB)` | `engine/database.py:570` (`upsert_lead_with_status`, invoked by GitHub Actions `.github/workflows/auto-scrape.yml` and local CLI cloud mode) | **Publishable key + Owner password login** (`engine/database.py:185` -> `role='authenticated'`, `auth.uid() = owner_user_id`; ZERO `service_role`) | **NO** | **YES.** `GRANT EXECUTE ... TO authenticated` is preserved, and `assert_owner_rpc_access()` permits the call immediately when `prospectiq.is_owner()` is `TRUE` (which compares signed `auth.uid()` against `prospectiq.app_config`). |
| `prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER)` | `engine/tracker.py:117` (`_check_and_increment_cloud`, invoked by GitHub Actions / CLI before SerpApi, Brave, and Hunter API calls) | **Publishable key + Owner password login** (`engine/database.py:185` -> `role='authenticated'`, `auth.uid() = owner_user_id`) | **NO** (Frontend reads `api_quotas` table via RLS `SELECT` only) | **YES.** Same Owner `authenticated` JWT path passes `prospectiq.is_owner()` inside `assert_owner_rpc_access()`. |
| `prospectiq.advance_target_cursor(UUID, INTEGER, INTEGER)` | `engine/database.py:1002` (`advance_target_cursor`, invoked by GitHub Actions / CLI `--queue` runs in `engine/main.py:548`) | **Publishable key + Owner password login** (`engine/database.py:185` -> `role='authenticated'`, `auth.uid() = owner_user_id`) | **NO** | **YES.** Same Owner `authenticated` JWT path passes `prospectiq.is_owner()` inside `assert_owner_rpc_access()`. |
| *(Frontend & Vercel API)* | `web/src/lib/prospectiqApi.ts`, `web/api/scrape-trigger.ts` | Publishable key + Owner JWT (`POST /api/scrape-trigger` + PostgREST table CRUD + Realtime) | Direct table CRUD only; **0** RPC calls | **YES.** No table grants or RLS policies change on `leads`, `scrape_jobs`, `target_queue`, `api_quotas`, `exclusions`, or `profiles`. |

### Why Non-Owners & `anon` Are Blocked After the Fix

- **Cadence Public-Signup Stranger (`authenticated` role, non-owner `sub`):**
  - Has `session_user = 'authenticator'` (PostgREST connection role) and JWT claim `role = 'authenticated'`.
  - In `assert_owner_rpc_access()`: `prospectiq.is_owner()` evaluates `FALSE` (because `auth.uid() != owner_user_id`), `v_direct_superuser` is `FALSE`, and `v_jwt_role = 'service_role'` is `FALSE` -> **raises `SQLSTATE 42501` (`Forbidden: ProspectIQ owner authentication required`)**.
- **Unauthenticated Visitor (`anon` role):**
  - Has **no `EXECUTE` privilege** (`REVOKE ALL ... FROM PUBLIC, anon`), rejected at the Postgres privilege layer (`42501 permission denied for function`) before the function body even executes.
- **SQL Editor Superuser (`postgres` / `supabase_admin`) & Emergency `service_role`:**
  - Direct SQL Editor runs have `session_user IN ('postgres', 'supabase_admin')` with `request.jwt.claims` unset, and explicit `service_role` JWT calls have `v_jwt_role = 'service_role'`, so administrative maintenance continues working safely.

---

## 2. Exact Order of Apply & Verification Steps (Do Today)

### Step 1 — Pre-Flight Inspection (Read-Only)
1. Open **Supabase Dashboard** -> project `shared-apps` -> **SQL Editor -> New Query**.
2. Paste and run [`proposals/01_shared_db_preflight.sql`](01_shared_db_preflight.sql).
3. Verify in the output:
   - Query 2 shows current `EXECUTE` grants on `upsert_lead`, `check_and_increment_quota`, `advance_target_cursor`.
   - Query 5 confirms `owner_user_id` is a valid UUID matching `muhammad.kamal.hq@gmail.com`.
   - Query 6 returns **0 rows** (proving zero objects in `cadence` or `public` depend on `prospectiq.*`).

### Step 2 — Apply Hardening Migration (`prospectiq.*` ONLY)
1. In the SQL Editor, paste and run the entire contents of [`proposals/01_shared_db_rpc_hardening.sql`](01_shared_db_rpc_hardening.sql).
2. Confirm clean transaction `COMMIT` with zero errors.

### Step 3 — Run Table-Free Post-Verify Simulation (`01_shared_db_postverify.sql`)
1. Paste and run [`proposals/01_shared_db_postverify.sql`](01_shared_db_postverify.sql) in the Supabase SQL Editor.
   - It creates **zero tables** (no Supabase missing-RLS modal or `42P01` prompt).
   - Every write-capable sub-block rolls itself back internally via a caught `SQLSTATE 'P0999'` exception even if the SQL Editor auto-commits.
2. Confirm the final `SELECT` result grid shows `status = 'PASS'` on every row across all 5 groups:
   - `grants`: `anon_can_run = false`, `search_path` pinned, `assert_owner_rpc_access` revoked from `authenticated`, `owner_user_id` valid.
   - `stranger` (Cadence public-signup user): `is_owner() = false`, 0 rows across 6 workspace tables, `app_config` denied, table `INSERT`s (`leads`, `scrape_jobs`, `exclusions`) denied, and all RPCs (`assert_owner_rpc_access`, `upsert_lead`, `check_and_increment_quota`, `advance_target_cursor`) rejected (`42501`).
   - `anon`: table `SELECT`/`INSERT` and all RPC `EXECUTE` calls denied (`42501`).
   - `owner`: `is_owner() = true`, table `SELECT`/`INSERT` and all 3 RPCs succeed (and roll back).
   - `cleanup`: `zero rows or cursor mutations left behind` (`before = after` across all 7 `prospectiq.*` tables and `target_queue.next_page_offset`).

### Step 4 — Manual GitHub Actions `workflow_dispatch` Verification (End-to-End Pipeline Proof)
1. Open GitHub -> `kamal-hq/prospectiq` -> **Actions** -> **ProspectIQ Auto-Scraper** -> **Run workflow**.
2. First run a **zero-credit smoke test** (`mode = mock`, `cities = ["Austin, TX"]`, `niches = ["Plumbing"]`, `max_results = 5`) OR a minimal live run (`mode = live`, `cities = ["Houston, TX"]`, `niches = ["Plumbing"]`, `max_results = 5`, or leave cities/niches blank to exercise `advance_target_cursor` in queue mode).
3. Confirm the GitHub Actions job completes green:
   - `database.get_supabase_schema_client()` signs in as Owner with publishable key.
   - `check_and_increment_quota` increments `prospectiq.api_quotas` (live mode).
   - `upsert_lead` writes/updates `prospectiq.leads`.
   - `advance_target_cursor` advances `prospectiq.target_queue` (when cities/niches left blank for queue mode).
   - `prospectiq.scrape_jobs` updates cleanly to `COMPLETED` in `https://kamal-prospectiq.vercel.app/`.

### Step 5 — Optional HTTP / Realtime Proof & Cadence Regression Check
1. If testing with a non-owner account created via Cadence (`STRANGER_JWT`):
   ```bash
   # Expect HTTP 403 / 42501 Forbidden
   curl -i -X POST "https://hlxkgikqmljthjsbhzhq.supabase.co/rest/v1/rpc/check_and_increment_quota" \
     -H "apikey: $NEXT_PUBLIC_SUPABASE_ANON_KEY" \
     -H "Authorization: Bearer $STRANGER_JWT" \
     -H "Content-Profile: prospectiq" \
     -H "Content-Type: application/json" \
     -d '{"p_month_key":"2099-01","p_provider":"serpapi","p_monthly_limit":250}'
   ```
2. Sign in to **Cadence** (`https://kamal-cadence.vercel.app`) and confirm normal Cadence reads and writes remain completely unaffected.

---

## 3. Emergency Rollback

If an unexpected regression occurs in the Owner pipeline:
1. Run [`proposals/01_shared_db_rpc_hardening_rollback.sql`](01_shared_db_rpc_hardening_rollback.sql) in the `shared-apps` SQL Editor.
2. Inspect why Owner calls failed (most commonly `prospectiq.app_config.owner_user_id` mismatch) before re-applying the hardened RPCs.
