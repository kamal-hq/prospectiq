# Shared-Database RPC Hardening Test Plan (`01_shared_db_rpc_hardening.sql`)

> **SHARED-DATABASE WARNING:** `shared-apps` (`https://hlxkgikqmljthjsbhzhq.supabase.co`) is shared with **Cadence** (public signup via email, Google, and GitHub). Every SQL change in `proposals/01_shared_db_rpc_hardening.sql` **must be checked against Cadence before applying**. This proposal touches ONLY objects inside schema `prospectiq.*` and never alters `public.*`, `cadence.*`, or `auth.*`.

---

## 1. Pre-Apply Checks Against Cadence

1. Confirm Cadence does not reference any object in schema `prospectiq.*` (expected: zero references; Cadence uses `cadence.*`).
2. Confirm `Exposed schemas` in Supabase Dashboard -> **Project Settings -> Data API** remains `public, cadence, prospectiq`.
3. Confirm `prospectiq.app_config` contains the exact Owner UUID for `muhammad.kamal.hq@gmail.com`:
   ```sql
   SELECT key, updated_at FROM prospectiq.app_config WHERE key = 'owner_user_id';
   ```

---

## 2. Automated SQL Proof (Run Inside a Rolled-Back Transaction in SQL Editor)

After applying `proposals/01_shared_db_rpc_hardening.sql`, run this verification script in the Supabase SQL Editor (the outer `ROLLBACK` ensures zero test data is left behind):

```sql
BEGIN;

-- A. Simulate a stranger signed up via Cadence (non-owner authenticated JWT)
SET LOCAL ROLE authenticated;
SELECT set_config(
    'request.jwt.claims',
    json_build_object(
        'sub', '00000000-0000-0000-0000-000000000001',
        'role', 'authenticated',
        'email', 'stranger@cadence-user.example'
    )::text,
    true
);

-- A1. Confirm is_owner() returns FALSE
SELECT prospectiq.is_owner() AS stranger_is_owner; -- MUST be false

-- A2. Confirm direct SELECT on all workspace tables returns 0 rows
SELECT count(*) AS stranger_leads FROM prospectiq.leads;               -- MUST be 0
SELECT count(*) AS stranger_jobs FROM prospectiq.scrape_jobs;          -- MUST be 0
SELECT count(*) AS stranger_queue FROM prospectiq.target_queue;        -- MUST be 0
SELECT count(*) AS stranger_quotas FROM prospectiq.api_quotas;         -- MUST be 0
SELECT count(*) AS stranger_exclusions FROM prospectiq.exclusions;     -- MUST be 0
SELECT count(*) AS stranger_profiles FROM prospectiq.profiles;         -- MUST be 0

-- A3. Confirm all 3 SECURITY DEFINER RPCs REJECT the stranger with 42501
DO $$
BEGIN
    BEGIN
        PERFORM prospectiq.upsert_lead('{"business_name":"Injected","city":"Austin, TX","industry":"Plumbing"}'::jsonb);
        RAISE EXCEPTION 'FAIL: stranger was allowed to call upsert_lead!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: upsert_lead rejected stranger (42501)';
    END;

    BEGIN
        PERFORM * FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
        RAISE EXCEPTION 'FAIL: stranger was allowed to call check_and_increment_quota!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: check_and_increment_quota rejected stranger (42501)';
    END;

    BEGIN
        PERFORM prospectiq.advance_target_cursor('00000000-0000-0000-0000-000000000001'::uuid, 1, 20);
        RAISE EXCEPTION 'FAIL: stranger was allowed to call advance_target_cursor!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: advance_target_cursor rejected stranger (42501)';
    END;
END;
$$;

RESET ROLE;

-- B. Simulate the ProspectIQ Owner JWT (reads real owner_user_id from app_config)
DO $$
DECLARE
    v_owner_id TEXT;
    v_outcome  TEXT;
BEGIN
    SELECT value INTO v_owner_id FROM prospectiq.app_config WHERE key = 'owner_user_id';
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', v_owner_id, 'role', 'authenticated')::text,
        true
    );
    SET LOCAL ROLE authenticated;

    IF NOT prospectiq.is_owner() THEN
        RAISE EXCEPTION 'FAIL: Owner is_owner() returned false!';
    END IF;

    -- Owner can invoke RPCs normally
    SELECT prospectiq.upsert_lead(
        '{"business_name":"Audit Smoke Test Co","city":"Austin, TX","industry":"Plumbing"}'::jsonb
    ) INTO v_outcome;
    RAISE NOTICE 'PASS: Owner upsert_lead returned %', v_outcome;
END;
$$;

ROLLBACK;
```

---

## 3. End-to-End HTTP & Realtime Proof (PostgREST + Realtime)

Using a test account signed up through Cadence (holding a real non-owner `authenticated` JWT `STRANGER_JWT`) and the publishable key (`NEXT_PUBLIC_SUPABASE_ANON_KEY`):

1. **RPC rejection check (must return HTTP 403 / `42501`):**
   ```bash
   curl -i -X POST "https://hlxkgikqmljthjsbhzhq.supabase.co/rest/v1/rpc/check_and_increment_quota" \
     -H "apikey: $NEXT_PUBLIC_SUPABASE_ANON_KEY" \
     -H "Authorization: Bearer $STRANGER_JWT" \
     -H "Content-Profile: prospectiq" \
     -H "Content-Type: application/json" \
     -d '{"p_month_key":"2099-01","p_provider":"serpapi","p_monthly_limit":250}'
   ```
2. **Anon rejection check (must return HTTP 401/403 permission denied):**
   ```bash
   curl -i "https://hlxkgikqmljthjsbhzhq.supabase.co/rest/v1/leads?select=id" \
     -H "apikey: $NEXT_PUBLIC_SUPABASE_ANON_KEY" \
     -H "Accept-Profile: prospectiq"
   ```
3. **Realtime isolation check:**
   - Open a Supabase Realtime JS client authenticated with `STRANGER_JWT` subscribed to `postgres_changes` on `{ schema: 'prospectiq', table: 'leads' }` and `{ schema: 'prospectiq', table: 'scrape_jobs' }`.
   - As Owner in ProspectIQ UI, update a lead's `outreach_notes`.
   - Confirm the stranger client receives **0** broadcast events.
4. **Owner regression check:**
   - Sign in as `muhammad.kamal.hq@gmail.com` on `https://kamal-prospectiq.vercel.app/`.
   - Verify Command Center, Lead Explorer, Lead Drawer notes save, Auto-Scraper queue toggle, and a `mock` mode dispatch via GitHub Actions (`auto-scrape.yml`) all succeed.
5. **Cadence regression check:**
   - Sign in on `https://kamal-cadence.vercel.app` and verify normal Cadence reads and writes work without errors.
