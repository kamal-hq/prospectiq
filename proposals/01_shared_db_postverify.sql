-- ============================================================================
-- POST-VERIFY PROOF SCRIPT (ZERO TABLES, ZERO PERSISTENCE, SINGLE RESULT GRID)
-- File: proposals/01_shared_db_postverify.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.* or cadence.* access/edits)
--
-- SAFETY GUARANTEES:
--   1. Creates NO tables (neither regular nor TEMP) -> never triggers Supabase
--      SQL Editor's missing-RLS dialog or 42P01 error.
--   2. Every write-capable sub-block ends by raising & catching SQLSTATE 'P0999',
--      rolling back its subtransaction even if the editor runs in autocommit.
--   3. Ends with ONE `SELECT` returning PASS/FAIL rows for grants, stranger
--      (authenticated non-owner), anon, owner, and before/after row-count proof.
-- ============================================================================

DO $audit$
DECLARE
    v_results               JSONB := '[]'::jsonb;
    v_owner_id              TEXT;
    v_owner_valid           BOOLEAN := FALSE;
    v_target_id             UUID;
    v_target_offset_before  INTEGER;
    v_target_offset_after   INTEGER;
    v_before_counts         JSONB;
    v_after_counts          JSONB;
    v_anon_exec_funcs       TEXT;
    v_unpinned_funcs        TEXT;
    v_assert_oid            OID;
    v_assert_auth_exec      BOOLEAN;
    v_cnt                   INTEGER;
    v_outcome               TEXT;
    v_allowed               BOOLEAN;
    v_calls_used            INTEGER;
    v_monthly_lim           INTEGER;
    v_sub_target_id         UUID;
    v_counts_match          BOOLEAN;
    v_offset_match          BOOLEAN;
BEGIN
    -- Clear any previous session verification state
    PERFORM set_config('app.audit_verify_results', '[]', false);

    -- ------------------------------------------------------------------------
    -- 0. PRE-CHECKS & BEFORE SNAPSHOT (Read-Only Superuser Context)
    -- ------------------------------------------------------------------------
    SELECT jsonb_build_object(
        'leads',        (SELECT count(*) FROM prospectiq.leads),
        'scrape_jobs',  (SELECT count(*) FROM prospectiq.scrape_jobs),
        'target_queue', (SELECT count(*) FROM prospectiq.target_queue),
        'api_quotas',   (SELECT count(*) FROM prospectiq.api_quotas),
        'exclusions',   (SELECT count(*) FROM prospectiq.exclusions),
        'profiles',     (SELECT count(*) FROM prospectiq.profiles),
        'app_config',   (SELECT count(*) FROM prospectiq.app_config)
    ) INTO v_before_counts;

    SELECT value
      INTO v_owner_id
      FROM prospectiq.app_config
     WHERE key = 'owner_user_id';

    v_owner_valid := (
        v_owner_id IS NOT NULL
        AND v_owner_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    );

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'owner_user_id configured in prospectiq.app_config',
        'status',      CASE WHEN v_owner_valid THEN 'PASS' ELSE 'FAIL' END,
        'detail',      CASE WHEN v_owner_valid THEN 'Valid UUID present' ELSE 'Missing or invalid owner_user_id' END
    ));

    SELECT id, next_page_offset
      INTO v_target_id, v_target_offset_before
      FROM prospectiq.target_queue
     ORDER BY priority ASC
     LIMIT 1;

    -- Check anon has ZERO EXECUTE on every SECURITY DEFINER function in prospectiq
    SELECT string_agg(p.proname, ', ' ORDER BY p.proname)
      INTO v_anon_exec_funcs
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.prosecdef
       AND has_function_privilege('anon', p.oid, 'execute');

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'anon_can_run = false on all SECURITY DEFINER functions',
        'status',      CASE WHEN v_anon_exec_funcs IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('anon can execute: ' || v_anon_exec_funcs, 'All SECURITY DEFINER functions deny anon EXECUTE')
    ));

    -- Check search_path is pinned on every SECURITY DEFINER function in prospectiq
    SELECT string_agg(p.proname, ', ' ORDER BY p.proname)
      INTO v_unpinned_funcs
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.prosecdef
       AND NOT EXISTS (
           SELECT 1
             FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) AS cfg
            WHERE cfg LIKE 'search_path=%'
       );

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'search_path pinned on all SECURITY DEFINER functions',
        'status',      CASE WHEN v_unpinned_funcs IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('Missing search_path on: ' || v_unpinned_funcs, 'All SECURITY DEFINER functions pin search_path')
    ));

    -- Check assert_owner_rpc_access exists and authenticated CANNOT execute it directly
    SELECT p.oid
      INTO v_assert_oid
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.proname = 'assert_owner_rpc_access'
     LIMIT 1;

    IF v_assert_oid IS NULL THEN
        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'grants',
            'check_name',  'assert_owner_rpc_access exists & revoked from authenticated',
            'status',      'FAIL',
            'detail',      'prospectiq.assert_owner_rpc_access() not found (run 01_shared_db_rpc_hardening.sql first)'
        ));
    ELSE
        v_assert_auth_exec := has_function_privilege('authenticated', v_assert_oid, 'execute');
        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'grants',
            'check_name',  'assert_owner_rpc_access exists & revoked from authenticated',
            'status',      CASE WHEN NOT v_assert_auth_exec THEN 'PASS' ELSE 'FAIL' END,
            'detail',      CASE WHEN NOT v_assert_auth_exec THEN 'authenticated EXECUTE = false' ELSE 'authenticated still has EXECUTE on internal helper' END
        ));
    END IF;

    -- ------------------------------------------------------------------------
    -- A. STRANGER (Simulated Cadence Public-Signup Authenticated User)
    --    Rolled back atomically at end of sub-block via caught SQLSTATE P0999.
    -- ------------------------------------------------------------------------
    BEGIN
        SET LOCAL ROLE authenticated;
        PERFORM set_config(
            'request.jwt.claims',
            json_build_object(
                'sub',   '00000000-0000-0000-0000-000000000001',
                'role',  'authenticated',
                'email', 'stranger@cadence-user.example'
            )::text,
            true
        );

        -- A1. is_owner() must return FALSE
        IF prospectiq.is_owner() THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'is_owner() returns false',
                'status',      'FAIL',
                'detail',      'is_owner() returned TRUE for non-owner sub'
            ));
        ELSE
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'is_owner() returns false',
                'status',      'PASS',
                'detail',      'Returned FALSE for Cadence stranger UUID'
            ));
        END IF;

        -- A2. SELECT on all 6 workspace tables must return 0 rows under RLS
        BEGIN
            SELECT (SELECT count(*) FROM prospectiq.leads)
                 + (SELECT count(*) FROM prospectiq.scrape_jobs)
                 + (SELECT count(*) FROM prospectiq.target_queue)
                 + (SELECT count(*) FROM prospectiq.api_quotas)
                 + (SELECT count(*) FROM prospectiq.exclusions)
                 + (SELECT count(*) FROM prospectiq.profiles)
              INTO v_cnt;
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'SELECT across 6 workspace tables returns 0 rows',
                'status',      CASE WHEN v_cnt = 0 THEN 'PASS' ELSE 'FAIL' END,
                'detail',      format('Total visible rows across 6 tables = %s', v_cnt)
            ));
        EXCEPTION WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'SELECT across 6 workspace tables returns 0 rows',
                'status',      'FAIL',
                'detail',      SQLERRM
            ));
        END;

        -- A3. SELECT on prospectiq.app_config must fail with 42501
        BEGIN
            PERFORM count(*) FROM prospectiq.app_config;
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'FAIL',
                'detail',      'app_config SELECT succeeded unexpectedly'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'PASS',
                'detail',      'Denied with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A4. Direct table INSERT on leads must be rejected by RLS
        BEGIN
            INSERT INTO prospectiq.leads (business_name, city, industry)
            VALUES ('__Audit Stranger Lead__', 'Austin, TX', 'Plumbing');
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.leads denied by RLS',
                'status',      'FAIL',
                'detail',      'Stranger INSERT into leads succeeded!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.leads denied by RLS',
                'status',      'PASS',
                'detail',      'Rejected by RLS (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.leads denied by RLS',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A5. Direct table INSERT on scrape_jobs must be rejected by RLS
        BEGIN
            INSERT INTO prospectiq.scrape_jobs (trigger_source, status)
            VALUES ('CLI', 'QUEUED');
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.scrape_jobs denied by RLS',
                'status',      'FAIL',
                'detail',      'Stranger INSERT into scrape_jobs succeeded!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.scrape_jobs denied by RLS',
                'status',      'PASS',
                'detail',      'Rejected by RLS (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.scrape_jobs denied by RLS',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A6. Direct table INSERT on exclusions must be rejected by RLS
        BEGIN
            INSERT INTO prospectiq.exclusions (pattern_type, pattern_value)
            VALUES ('DOMAIN', '__audit_stranger__.invalid');
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.exclusions denied by RLS',
                'status',      'FAIL',
                'detail',      'Stranger INSERT into exclusions succeeded!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.exclusions denied by RLS',
                'status',      'PASS',
                'detail',      'Rejected by RLS (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'INSERT into prospectiq.exclusions denied by RLS',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A7. Direct RPC assert_owner_rpc_access() must fail with 42501
        BEGIN
            PERFORM prospectiq.assert_owner_rpc_access();
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC assert_owner_rpc_access() denied',
                'status',      'FAIL',
                'detail',      'Stranger invoked assert_owner_rpc_access()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC assert_owner_rpc_access() denied',
                'status',      'PASS',
                'detail',      'Rejected with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC assert_owner_rpc_access() denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A8. RPC upsert_lead must reject stranger with 42501
        BEGIN
            PERFORM prospectiq.upsert_lead('{"business_name":"__Audit Stranger Inject__","city":"Austin, TX","industry":"Plumbing"}'::jsonb);
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC upsert_lead() denied',
                'status',      'FAIL',
                'detail',      'Stranger invoked upsert_lead()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC upsert_lead() denied',
                'status',      'PASS',
                'detail',      'Rejected with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC upsert_lead() denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A9. RPC check_and_increment_quota must reject stranger with 42501
        BEGIN
            PERFORM * FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC check_and_increment_quota() denied',
                'status',      'FAIL',
                'detail',      'Stranger invoked check_and_increment_quota()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC check_and_increment_quota() denied',
                'status',      'PASS',
                'detail',      'Rejected with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC check_and_increment_quota() denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- A10. RPC advance_target_cursor must reject stranger with 42501
        BEGIN
            PERFORM prospectiq.advance_target_cursor(
                COALESCE(v_target_id, '00000000-0000-0000-0000-000000000001'::uuid),
                1,
                20
            );
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC advance_target_cursor() denied',
                'status',      'FAIL',
                'detail',      'Stranger invoked advance_target_cursor()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC advance_target_cursor() denied',
                'status',      'PASS',
                'detail',      'Rejected with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'stranger',
                'check_name',  'RPC advance_target_cursor() denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        RAISE EXCEPTION '__AUDIT_SUBTX_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION WHEN SQLSTATE 'P0999' THEN
        NULL;
    END;

    -- ------------------------------------------------------------------------
    -- B. ANON (Unauthenticated Caller)
    --    Rolled back atomically at end of sub-block via caught SQLSTATE P0999.
    -- ------------------------------------------------------------------------
    BEGIN
        SET LOCAL ROLE anon;
        PERFORM set_config('request.jwt.claims', '{"role":"anon"}'::text, true);

        -- B1. SELECT leads denied
        BEGIN
            PERFORM id FROM prospectiq.leads LIMIT 1;
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.leads denied',
                'status',      'FAIL',
                'detail',      'anon read leads!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.leads denied',
                'status',      'PASS',
                'detail',      'Denied with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.leads denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B2. SELECT app_config denied
        BEGIN
            PERFORM count(*) FROM prospectiq.app_config;
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'FAIL',
                'detail',      'anon read app_config!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'PASS',
                'detail',      'Denied with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'SELECT prospectiq.app_config denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B3. INSERT leads denied
        BEGIN
            INSERT INTO prospectiq.leads (business_name, city, industry)
            VALUES ('__Audit Anon Lead__', 'Austin, TX', 'Plumbing');
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'INSERT into prospectiq.leads denied',
                'status',      'FAIL',
                'detail',      'anon inserted into leads!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'INSERT into prospectiq.leads denied',
                'status',      'PASS',
                'detail',      'Denied with SQLSTATE 42501'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'INSERT into prospectiq.leads denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B4. RPC is_owner() EXECUTE denied
        BEGIN
            PERFORM prospectiq.is_owner();
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC is_owner() EXECUTE denied',
                'status',      'FAIL',
                'detail',      'anon executed is_owner()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC is_owner() EXECUTE denied',
                'status',      'PASS',
                'detail',      'EXECUTE denied (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC is_owner() EXECUTE denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B5. RPC upsert_lead() EXECUTE denied
        BEGIN
            PERFORM prospectiq.upsert_lead('{"business_name":"__Audit Anon Inject__","city":"Austin, TX","industry":"Plumbing"}'::jsonb);
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC upsert_lead() EXECUTE denied',
                'status',      'FAIL',
                'detail',      'anon executed upsert_lead()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC upsert_lead() EXECUTE denied',
                'status',      'PASS',
                'detail',      'EXECUTE denied (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC upsert_lead() EXECUTE denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B6. RPC check_and_increment_quota() EXECUTE denied
        BEGIN
            PERFORM * FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC check_and_increment_quota() EXECUTE denied',
                'status',      'FAIL',
                'detail',      'anon executed check_and_increment_quota()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC check_and_increment_quota() EXECUTE denied',
                'status',      'PASS',
                'detail',      'EXECUTE denied (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC check_and_increment_quota() EXECUTE denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        -- B7. RPC advance_target_cursor() EXECUTE denied
        BEGIN
            PERFORM prospectiq.advance_target_cursor(
                COALESCE(v_target_id, '00000000-0000-0000-0000-000000000001'::uuid),
                1,
                20
            );
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC advance_target_cursor() EXECUTE denied',
                'status',      'FAIL',
                'detail',      'anon executed advance_target_cursor()!'
            ));
        EXCEPTION WHEN insufficient_privilege THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC advance_target_cursor() EXECUTE denied',
                'status',      'PASS',
                'detail',      'EXECUTE denied (42501)'
            ));
        WHEN OTHERS THEN
            v_results := v_results || jsonb_build_array(jsonb_build_object(
                'check_group', 'anon',
                'check_name',  'RPC advance_target_cursor() EXECUTE denied',
                'status',      'FAIL',
                'detail',      format('Unexpected SQLSTATE %s: %s', SQLSTATE, SQLERRM)
            ));
        END;

        RAISE EXCEPTION '__AUDIT_SUBTX_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION WHEN SQLSTATE 'P0999' THEN
        NULL;
    END;

    -- ------------------------------------------------------------------------
    -- C. OWNER (Authenticated Owner UUID from prospectiq.app_config)
    --    Rolled back atomically at end of sub-block via caught SQLSTATE P0999.
    -- ------------------------------------------------------------------------
    IF NOT v_owner_valid THEN
        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'owner',
            'check_name',  'owner suite skipped',
            'status',      'FAIL',
            'detail',      'Cannot simulate owner without valid owner_user_id in app_config'
        ));
    ELSE
        BEGIN
            v_sub_target_id := v_target_id;
            IF v_sub_target_id IS NULL THEN
                INSERT INTO prospectiq.target_queue (city, industry, enabled, priority)
                VALUES ('__Audit Smoke City, TX__', 'Plumbing', TRUE, 99)
                RETURNING id INTO v_sub_target_id;
            END IF;

            PERFORM set_config(
                'request.jwt.claims',
                json_build_object('sub', v_owner_id, 'role', 'authenticated')::text,
                true
            );
            SET LOCAL ROLE authenticated;

            -- C1. is_owner() must return TRUE
            IF prospectiq.is_owner() THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'is_owner() returns true',
                    'status',      'PASS',
                    'detail',      'Returned TRUE for Owner UUID'
                ));
            ELSE
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'is_owner() returns true',
                    'status',      'FAIL',
                    'detail',      'is_owner() returned FALSE for configured owner_user_id'
                ));
            END IF;

            -- C2. SELECT leads succeeds under Owner RLS
            BEGIN
                SELECT count(*) INTO v_cnt FROM prospectiq.leads;
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'SELECT prospectiq.leads allowed',
                    'status',      'PASS',
                    'detail',      format('Visible leads count = %s', v_cnt)
                ));
            EXCEPTION WHEN OTHERS THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'SELECT prospectiq.leads allowed',
                    'status',      'FAIL',
                    'detail',      format('SQLSTATE %s: %s', SQLSTATE, SQLERRM)
                ));
            END;

            -- C3. Direct table INSERT into exclusions allowed (rolled back by P0999)
            BEGIN
                INSERT INTO prospectiq.exclusions (pattern_type, pattern_value, reason)
                VALUES ('DOMAIN', '__audit_smoke_owner__.invalid', 'postverify rollback test');
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'INSERT into prospectiq.exclusions allowed (rolled back)',
                    'status',      'PASS',
                    'detail',      'Owner table write succeeded and rolled back'
                ));
            EXCEPTION WHEN OTHERS THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'INSERT into prospectiq.exclusions allowed (rolled back)',
                    'status',      'FAIL',
                    'detail',      format('SQLSTATE %s: %s', SQLSTATE, SQLERRM)
                ));
            END;

            -- C4. RPC upsert_lead succeeds (rolled back by P0999)
            BEGIN
                SELECT prospectiq.upsert_lead(
                    '{"business_name":"__Audit Smoke Test Co__","city":"Austin, TX","industry":"Plumbing"}'::jsonb
                ) INTO v_outcome;
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC upsert_lead() allowed (rolled back)',
                    'status',      CASE WHEN v_outcome IN ('inserted', 'updated', 'skipped_domain_dup') THEN 'PASS' ELSE 'FAIL' END,
                    'detail',      format('Returned %s (rolled back)', COALESCE(v_outcome, 'NULL'))
                ));
            EXCEPTION WHEN OTHERS THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC upsert_lead() allowed (rolled back)',
                    'status',      'FAIL',
                    'detail',      format('SQLSTATE %s: %s', SQLSTATE, SQLERRM)
                ));
            END;

            -- C5. RPC check_and_increment_quota succeeds (rolled back by P0999)
            BEGIN
                SELECT allowed, calls_used, monthly_limit
                  INTO v_allowed, v_calls_used, v_monthly_lim
                  FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 250);
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC check_and_increment_quota() allowed (rolled back)',
                    'status',      CASE WHEN v_allowed AND v_calls_used >= 1 THEN 'PASS' ELSE 'FAIL' END,
                    'detail',      format('allowed=%s, used=%s/%s (rolled back)', v_allowed, v_calls_used, v_monthly_lim)
                ));
            EXCEPTION WHEN OTHERS THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC check_and_increment_quota() allowed (rolled back)',
                    'status',      'FAIL',
                    'detail',      format('SQLSTATE %s: %s', SQLSTATE, SQLERRM)
                ));
            END;

            -- C6. RPC advance_target_cursor succeeds (rolled back by P0999)
            BEGIN
                PERFORM prospectiq.advance_target_cursor(v_sub_target_id, 1, 20);
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC advance_target_cursor() allowed (rolled back)',
                    'status',      'PASS',
                    'detail',      format('Cursor advanced cleanly for %s (rolled back)', v_sub_target_id)
                ));
            EXCEPTION WHEN OTHERS THEN
                v_results := v_results || jsonb_build_array(jsonb_build_object(
                    'check_group', 'owner',
                    'check_name',  'RPC advance_target_cursor() allowed (rolled back)',
                    'status',      'FAIL',
                    'detail',      format('SQLSTATE %s: %s', SQLSTATE, SQLERRM)
                ));
            END;

            RAISE EXCEPTION '__AUDIT_SUBTX_ROLLBACK__' USING ERRCODE = 'P0999';
        EXCEPTION WHEN SQLSTATE 'P0999' THEN
            NULL;
        END;
    END IF;

    -- ------------------------------------------------------------------------
    -- D. AFTER SNAPSHOT & ZERO-PERSISTENCE PROOF
    -- ------------------------------------------------------------------------
    SELECT jsonb_build_object(
        'leads',        (SELECT count(*) FROM prospectiq.leads),
        'scrape_jobs',  (SELECT count(*) FROM prospectiq.scrape_jobs),
        'target_queue', (SELECT count(*) FROM prospectiq.target_queue),
        'api_quotas',   (SELECT count(*) FROM prospectiq.api_quotas),
        'exclusions',   (SELECT count(*) FROM prospectiq.exclusions),
        'profiles',     (SELECT count(*) FROM prospectiq.profiles),
        'app_config',   (SELECT count(*) FROM prospectiq.app_config)
    ) INTO v_after_counts;

    IF v_target_id IS NOT NULL THEN
        SELECT next_page_offset
          INTO v_target_offset_after
          FROM prospectiq.target_queue
         WHERE id = v_target_id;
    ELSE
        v_target_offset_after := NULL;
    END IF;

    v_counts_match := (v_before_counts = v_after_counts);
    v_offset_match := (v_target_offset_before IS NOT DISTINCT FROM v_target_offset_after);

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'cleanup',
        'check_name',  'zero rows or cursor mutations left behind',
        'status',      CASE WHEN v_counts_match AND v_offset_match THEN 'PASS' ELSE 'FAIL' END,
        'detail',      format(
                           'before=%s | after=%s | target_offset=%s->%s',
                           v_before_counts::text,
                           v_after_counts::text,
                           COALESCE(v_target_offset_before::text, 'none'),
                           COALESCE(v_target_offset_after::text, 'none')
                       )
    ));

    PERFORM set_config('app.audit_verify_results', v_results::text, false);
END;
$audit$;

-- Final single result set rendered directly by Supabase SQL Editor:
SELECT
    row_number() OVER () AS step,
    r.check_group,
    r.check_name,
    r.status,
    r.detail
FROM jsonb_to_recordset(
    COALESCE(NULLIF(current_setting('app.audit_verify_results', true), ''), '[]')::jsonb
) AS r(check_group TEXT, check_name TEXT, status TEXT, detail TEXT);
