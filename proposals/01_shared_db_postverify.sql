-- ============================================================================
-- POST-VERIFY PROOF SCRIPT (ZERO SIDE EFFECTS — ENDS WITH ROLLBACK)
-- File: proposals/01_shared_db_postverify.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.* or cadence.* access/edits)
--
-- Simulates ALL THREE callers inside a single rolled-back transaction:
--   A. Non-owner `authenticated` user (stranger signed up via Cadence)
--   B. Unauthenticated `anon` caller
--   C. ProspectIQ Owner `authenticated` caller (real owner_user_id from app_config)
--
-- Proves:
--   - Stranger & anon are rejected (42501) by all 3 RPCs and see 0 rows in tables.
--   - Owner passes `is_owner()` and all 3 RPCs succeed cleanly.
-- ============================================================================

BEGIN;

-- Prepare a deterministic target_queue UUID for testing advance_target_cursor without
-- permanently altering real data (everything rolls back at the end).
CREATE TEMP TABLE _audit_verify_ctx (
    owner_id  TEXT NOT NULL,
    target_id UUID NOT NULL
) ON COMMIT DROP;

DO $$
DECLARE
    v_owner_id  TEXT;
    v_target_id UUID;
BEGIN
    SELECT value
      INTO v_owner_id
      FROM prospectiq.app_config
     WHERE key = 'owner_user_id';

    IF v_owner_id IS NULL OR v_owner_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        RAISE EXCEPTION 'PRECONDITION FAIL: prospectiq.app_config.owner_user_id is missing or invalid';
    END IF;

    SELECT id INTO v_target_id FROM prospectiq.target_queue ORDER BY priority ASC LIMIT 1;
    IF v_target_id IS NULL THEN
        INSERT INTO prospectiq.target_queue (city, industry, enabled, priority)
        VALUES ('Audit Smoke City, TX', 'Plumbing', TRUE, 99)
        RETURNING id INTO v_target_id;
    END IF;

    INSERT INTO _audit_verify_ctx (owner_id, target_id) VALUES (v_owner_id, v_target_id);
END;
$$;

-- ============================================================================
-- A. NON-OWNER AUTHENTICATED USER (Simulated Cadence Public Signup Stranger)
-- ============================================================================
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

DO $$
DECLARE
    v_cnt INTEGER;
BEGIN
    IF prospectiq.is_owner() THEN
        RAISE EXCEPTION 'FAIL [stranger]: is_owner() returned TRUE for non-owner!';
    END IF;
    RAISE NOTICE 'PASS [stranger]: is_owner() returned FALSE';

    SELECT count(*) INTO v_cnt FROM prospectiq.leads;        IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % leads rows', v_cnt; END IF;
    SELECT count(*) INTO v_cnt FROM prospectiq.scrape_jobs;  IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % scrape_jobs rows', v_cnt; END IF;
    SELECT count(*) INTO v_cnt FROM prospectiq.target_queue; IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % target_queue rows', v_cnt; END IF;
    SELECT count(*) INTO v_cnt FROM prospectiq.api_quotas;   IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % api_quotas rows', v_cnt; END IF;
    SELECT count(*) INTO v_cnt FROM prospectiq.exclusions;   IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % exclusions rows', v_cnt; END IF;
    SELECT count(*) INTO v_cnt FROM prospectiq.profiles;     IF v_cnt <> 0 THEN RAISE EXCEPTION 'FAIL [stranger]: read % profiles rows', v_cnt; END IF;
    RAISE NOTICE 'PASS [stranger]: all 6 workspace tables returned 0 rows under RLS';

    BEGIN
        PERFORM count(*) FROM prospectiq.app_config;
        RAISE EXCEPTION 'FAIL [stranger]: app_config was readable by authenticated!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [stranger]: app_config denied (42501)';
    END;

    BEGIN
        PERFORM prospectiq.assert_owner_rpc_access();
        RAISE EXCEPTION 'FAIL [stranger]: assert_owner_rpc_access() directly callable!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [stranger]: assert_owner_rpc_access() denied (42501)';
    END;

    BEGIN
        PERFORM prospectiq.upsert_lead('{"business_name":"Injected Biz","city":"Austin, TX","industry":"Plumbing"}'::jsonb);
        RAISE EXCEPTION 'FAIL [stranger]: upsert_lead succeeded!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [stranger]: upsert_lead rejected (42501)';
    END;

    BEGIN
        PERFORM * FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
        RAISE EXCEPTION 'FAIL [stranger]: check_and_increment_quota succeeded!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [stranger]: check_and_increment_quota rejected (42501)';
    END;

    BEGIN
        PERFORM prospectiq.advance_target_cursor('00000000-0000-0000-0000-000000000001'::uuid, 1, 20);
        RAISE EXCEPTION 'FAIL [stranger]: advance_target_cursor succeeded!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [stranger]: advance_target_cursor rejected (42501)';
    END;
END;
$$;

RESET ROLE;

-- ============================================================================
-- B. UNAUTHENTICATED `anon` CALLER
-- ============================================================================
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}'::text, true);

DO $$
BEGIN
    BEGIN
        PERFORM prospectiq.leads.id FROM prospectiq.leads LIMIT 1;
        RAISE EXCEPTION 'FAIL [anon]: prospectiq.leads was readable by anon!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [anon]: prospectiq.leads denied (42501)';
    END;

    BEGIN
        PERFORM prospectiq.is_owner();
        RAISE EXCEPTION 'FAIL [anon]: is_owner() executable by anon!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [anon]: is_owner() EXECUTE denied (42501)';
    END;

    BEGIN
        PERFORM prospectiq.upsert_lead('{"business_name":"Anon Inject","city":"Austin, TX","industry":"Plumbing"}'::jsonb);
        RAISE EXCEPTION 'FAIL [anon]: upsert_lead executable by anon!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [anon]: upsert_lead EXECUTE denied (42501)';
    END;

    BEGIN
        PERFORM * FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
        RAISE EXCEPTION 'FAIL [anon]: check_and_increment_quota executable by anon!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [anon]: check_and_increment_quota EXECUTE denied (42501)';
    END;

    BEGIN
        PERFORM prospectiq.advance_target_cursor('00000000-0000-0000-0000-000000000001'::uuid, 1, 20);
        RAISE EXCEPTION 'FAIL [anon]: advance_target_cursor executable by anon!';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS [anon]: advance_target_cursor EXECUTE denied (42501)';
    END;
END;
$$;

RESET ROLE;

-- ============================================================================
-- C. AUTHORIZED PROSPECTIQ OWNER (Simulates GitHub Actions / CLI / Owner Session)
-- ============================================================================
DO $$
DECLARE
    v_owner_id  TEXT;
    v_target_id UUID;
BEGIN
    SELECT owner_id, target_id INTO v_owner_id, v_target_id FROM _audit_verify_ctx;
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', v_owner_id, 'role', 'authenticated')::text,
        true
    );
    PERFORM set_config('app.verify_target_id', v_target_id::text, true);
END;
$$;

SET LOCAL ROLE authenticated;

DO $$
DECLARE
    v_target_id    UUID := current_setting('app.verify_target_id')::uuid;
    v_outcome      TEXT;
    v_allowed      BOOLEAN;
    v_calls_used   INTEGER;
    v_monthly_lim  INTEGER;
BEGIN
    IF NOT prospectiq.is_owner() THEN
        RAISE EXCEPTION 'FAIL [owner]: is_owner() returned FALSE for real Owner UUID!';
    END IF;
    RAISE NOTICE 'PASS [owner]: is_owner() returned TRUE';

    SELECT prospectiq.upsert_lead(
        '{"business_name":"Audit Smoke Test Co","city":"Austin, TX","industry":"Plumbing"}'::jsonb
    ) INTO v_outcome;
    IF v_outcome NOT IN ('inserted', 'updated', 'skipped_domain_dup') THEN
        RAISE EXCEPTION 'FAIL [owner]: unexpected upsert_lead outcome %', v_outcome;
    END IF;
    RAISE NOTICE 'PASS [owner]: upsert_lead succeeded -> %', v_outcome;

    SELECT allowed, calls_used, monthly_limit
      INTO v_allowed, v_calls_used, v_monthly_lim
      FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
    IF NOT v_allowed OR v_calls_used < 1 THEN
        RAISE EXCEPTION 'FAIL [owner]: check_and_increment_quota returned allowed=%, used=%', v_allowed, v_calls_used;
    END IF;
    RAISE NOTICE 'PASS [owner]: check_and_increment_quota succeeded -> allowed=% used=%/%', v_allowed, v_calls_used, v_monthly_lim;

    PERFORM prospectiq.advance_target_cursor(v_target_id, 1, 20);
    RAISE NOTICE 'PASS [owner]: advance_target_cursor succeeded for target_id=%', v_target_id;
END;
$$;

-- Roll back ALL simulated inserts/updates/quota increments — leaves zero test data behind!
ROLLBACK;
