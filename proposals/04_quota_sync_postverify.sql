-- ============================================================================
-- POST-VERIFY PROOF SCRIPT (ZERO TABLES, ZERO PERSISTENCE, SINGLE RESULT GRID)
-- File: proposals/04_quota_sync_postverify.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.*, cadence.*, or auth.* edits)
--
-- SAFETY GUARANTEES:
--   1. Creates NO tables (neither regular nor TEMP) -> avoids Supabase SQL
--      Editor missing-RLS dialog and 42P01 error.
--   2. Rolls back all test mutations via SQLSTATE 'P0999' subtransaction catch.
--   3. Ends with ONE `SELECT` returning PASS/FAIL rows across columns, grants,
--      search_path, stranger/anon rejection, and Owner RPC verification.
-- ============================================================================

DO $verify$
DECLARE
    v_results            JSONB := '[]'::jsonb;
    v_owner_id           TEXT;
    v_missing_cols       TEXT;
    v_anon_exec_funcs    TEXT;
    v_unpinned_funcs     TEXT;
    v_before_quotas      JSONB;
    v_after_quotas       JSONB;
    v_outcome            TEXT;
    v_allowed            BOOLEAN;
    v_used               INTEGER;
    v_limit              INTEGER;
    v_refunded           INTEGER;
BEGIN
    PERFORM set_config('app.quota_verify_results', '[]', false);

    SELECT cfg.value
      INTO v_owner_id
      FROM prospectiq.app_config cfg
     WHERE cfg.key = 'owner_user_id';

    -- 1. Verify `reset_at` and `metadata` columns exist on `prospectiq.api_quotas`
    WITH expected_cols(col_name) AS (
        VALUES ('reset_at'), ('metadata')
    )
    SELECT string_agg(e.col_name, ', ' ORDER BY e.col_name)
      INTO v_missing_cols
      FROM expected_cols e
     WHERE NOT EXISTS (
         SELECT 1
           FROM information_schema.columns c
          WHERE c.table_schema = 'prospectiq'
            AND c.table_name = 'api_quotas'
            AND c.column_name = e.col_name
     );

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'schema',
        'check_name',  'reset_at and metadata columns exist on prospectiq.api_quotas',
        'status',      CASE WHEN v_missing_cols IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('Missing columns: ' || v_missing_cols, 'All new columns present')
    ));

    -- 2. Verify anon EXECUTE = false and pinned search_path across quota RPCs
    SELECT string_agg(p.proname, ', ' ORDER BY p.proname)
      INTO v_anon_exec_funcs
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.proname IN ('check_and_increment_quota', 'decrement_api_quota', 'sync_api_quota')
       AND has_function_privilege('anon', p.oid, 'execute');

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'quota RPCs deny anon EXECUTE',
        'status',      CASE WHEN v_anon_exec_funcs IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('anon allowed on: ' || v_anon_exec_funcs, 'All 3 quota RPCs deny anon')
    ));

    SELECT string_agg(p.proname, ', ' ORDER BY p.proname)
      INTO v_unpinned_funcs
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.proname IN ('check_and_increment_quota', 'decrement_api_quota', 'sync_api_quota')
       AND NOT EXISTS (
           SELECT 1
             FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) cfg
            WHERE cfg LIKE 'search_path=%'
              AND cfg NOT LIKE '%pg_temp%'
       );

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'quota RPCs pin search_path without pg_temp',
        'status',      CASE WHEN v_unpinned_funcs IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('Unpinned: ' || v_unpinned_funcs, 'All 3 quota RPCs pin search_path')
    ));

    SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.month_key, q.provider), '[]'::jsonb)
      INTO v_before_quotas
      FROM prospectiq.api_quotas q;

    -- 3. Stranger rejection on decrement_api_quota & sync_api_quota
    v_outcome := 'UNEXPECTED_ALLOW';
    BEGIN
        PERFORM set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000999","role":"authenticated"}', true);
        SET LOCAL ROLE authenticated;
        PERFORM prospectiq.decrement_api_quota('2026-12', 'serpapi', 1);
        RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN v_outcome := 'DENIED_42501';
        WHEN SQLSTATE 'P0999' THEN v_outcome := 'UNEXPECTED_ALLOW';
        WHEN OTHERS THEN v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
    END;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'stranger',
        'check_name',  'decrement_api_quota rejects non-owner authenticated user',
        'status',      CASE WHEN v_outcome = 'DENIED_42501' THEN 'PASS' ELSE 'FAIL' END,
        'detail',      v_outcome
    ));

    v_outcome := 'UNEXPECTED_ALLOW';
    BEGIN
        PERFORM set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000999","role":"authenticated"}', true);
        SET LOCAL ROLE authenticated;
        PERFORM prospectiq.sync_api_quota('2026-12', 'serpapi', 0, 500, NOW(), '{}'::jsonb);
        RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN v_outcome := 'DENIED_42501';
        WHEN SQLSTATE 'P0999' THEN v_outcome := 'UNEXPECTED_ALLOW';
        WHEN OTHERS THEN v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
    END;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'stranger',
        'check_name',  'sync_api_quota rejects non-owner authenticated user',
        'status',      CASE WHEN v_outcome = 'DENIED_42501' THEN 'PASS' ELSE 'FAIL' END,
        'detail',      v_outcome
    ));

    -- 4. Anon rejection
    v_outcome := 'UNEXPECTED_ALLOW';
    BEGIN
        PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
        SET LOCAL ROLE anon;
        PERFORM prospectiq.sync_api_quota('2026-12', 'serpapi', 0, 500, NOW(), '{}'::jsonb);
        RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN v_outcome := 'DENIED_42501';
        WHEN SQLSTATE 'P0999' THEN v_outcome := 'UNEXPECTED_ALLOW';
        WHEN OTHERS THEN v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
    END;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'anon',
        'check_name',  'sync_api_quota rejects anon caller',
        'status',      CASE WHEN v_outcome = 'DENIED_42501' THEN 'PASS' ELSE 'FAIL' END,
        'detail',      v_outcome
    ));

    -- 5. Owner path: sync_api_quota + check_and_increment_quota (500 ceiling) + decrement_api_quota
    IF v_owner_id IS NOT NULL THEN
        v_outcome := 'NOT_RUN';
        BEGIN
            PERFORM set_config(
                'request.jwt.claims',
                jsonb_build_object('sub', v_owner_id, 'role', 'authenticated')::text,
                true
            );
            SET LOCAL ROLE authenticated;
            PERFORM prospectiq.sync_api_quota('2099-01', 'serpapi', 29, 500, '2099-02-03T00:00:00Z'::timestamptz, '{"test":true}'::jsonb);
            SELECT q.allowed, q.calls_used, q.monthly_limit
              INTO v_allowed, v_used, v_limit
              FROM prospectiq.check_and_increment_quota('2099-01', 'serpapi', 500) q;
            SELECT prospectiq.decrement_api_quota('2099-01', 'serpapi', 1) INTO v_refunded;
            v_outcome := CASE
                WHEN v_allowed AND v_used = 30 AND v_limit = 500 AND v_refunded = 29 THEN 'ALLOWED_AND_ROLLED_BACK'
                ELSE format('UNEXPECTED_VALUES: allowed=%s used=%s limit=%s refunded=%s', v_allowed, v_used, v_limit, v_refunded)
            END;
            RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
        EXCEPTION
            WHEN SQLSTATE 'P0999' THEN NULL;
            WHEN OTHERS THEN v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
        END;

        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'owner',
            'check_name',  'Owner sync + 500-limit increment + refund succeed and roll back',
            'status',      CASE WHEN v_outcome = 'ALLOWED_AND_ROLLED_BACK' THEN 'PASS' ELSE 'FAIL' END,
            'detail',      v_outcome
        ));
    END IF;

    SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.month_key, q.provider), '[]'::jsonb)
      INTO v_after_quotas
      FROM prospectiq.api_quotas q;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'cleanup',
        'check_name',  'api_quotas unchanged after verify',
        'status',      CASE WHEN v_before_quotas = v_after_quotas THEN 'PASS' ELSE 'FAIL' END,
        'detail',      CASE WHEN v_before_quotas = v_after_quotas THEN 'Zero persisted mutations' ELSE 'Table mutated unexpectedly' END
    ));

    PERFORM set_config('app.quota_verify_results', v_results::text, false);
END;
$verify$;

SELECT
    row_number() OVER () AS step,
    r.check_group,
    r.check_name,
    r.status,
    r.detail
FROM jsonb_to_recordset(
    COALESCE(NULLIF(current_setting('app.quota_verify_results', true), ''), '[]')::jsonb
) AS r(check_group TEXT, check_name TEXT, status TEXT, detail TEXT);
