-- ============================================================================
-- POST-VERIFY PROOF SCRIPT (ZERO TABLES, ZERO PERSISTENCE, SINGLE RESULT GRID)
-- File: proposals/03_adaptive_queue_postverify.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.*, cadence.*, or auth.* edits)
--
-- SAFETY GUARANTEES:
--   1. Creates NO tables (neither regular nor TEMP) -> avoids Supabase SQL
--      Editor's missing-RLS dialog and 42P01 error.
--   2. Rolls back all test mutations via SQLSTATE 'P0999' subtransaction catch.
--   3. Ends with ONE `SELECT` returning PASS/FAIL rows across columns, grants,
--      stranger (authenticated non-owner), anon, and owner RPC execution.
-- ============================================================================

DO $verify$
DECLARE
    v_results            JSONB := '[]'::jsonb;
    v_owner_id           TEXT;
    v_target_id          UUID;
    v_missing_cols       TEXT;
    v_proc_oid           OID;
    v_anon_exec          BOOLEAN := TRUE;
    v_auth_exec          BOOLEAN := FALSE;
    v_search_path_pinned BOOLEAN := FALSE;
    v_before_snapshot    JSONB;
    v_after_snapshot     JSONB;
    v_outcome            TEXT;
BEGIN
    PERFORM set_config('app.adaptive_verify_results', '[]', false);

    SELECT cfg.value
      INTO v_owner_id
      FROM prospectiq.app_config cfg
     WHERE cfg.key = 'owner_user_id';

    SELECT t.id
      INTO v_target_id
      FROM prospectiq.target_queue t
     ORDER BY t.priority ASC
     LIMIT 1;

    -- 1. Verify all 7 adaptive telemetry columns exist on prospectiq.target_queue
    WITH expected_cols(col_name) AS (
        VALUES
            ('last_discovered_count'),
            ('last_inserted_count'),
            ('last_duplicate_count'),
            ('last_duplicate_rate'),
            ('consecutive_low_yield'),
            ('cooldown_until'),
            ('exhausted')
    )
    SELECT string_agg(e.col_name, ', ' ORDER BY e.col_name)
      INTO v_missing_cols
      FROM expected_cols e
     WHERE NOT EXISTS (
         SELECT 1
           FROM information_schema.columns c
          WHERE c.table_schema = 'prospectiq'
            AND c.table_name = 'target_queue'
            AND c.column_name = e.col_name
     );

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'schema',
        'check_name',  '7 adaptive columns exist on prospectiq.target_queue',
        'status',      CASE WHEN v_missing_cols IS NULL THEN 'PASS' ELSE 'FAIL' END,
        'detail',      COALESCE('Missing columns: ' || v_missing_cols, 'All 7 columns present')
    ));

    -- 2. Verify RPC grants and search_path pinning
    SELECT p.oid,
           has_function_privilege('anon', p.oid, 'execute'),
           has_function_privilege('authenticated', p.oid, 'execute'),
           EXISTS (
               SELECT 1
                 FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) cfg
                WHERE cfg LIKE 'search_path=%'
                  AND cfg NOT LIKE '%pg_temp%'
           )
      INTO v_proc_oid, v_anon_exec, v_auth_exec, v_search_path_pinned
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'prospectiq'
       AND p.proname = 'record_target_yield';

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'record_target_yield exists & denies anon EXECUTE',
        'status',      CASE WHEN v_proc_oid IS NOT NULL AND NOT v_anon_exec AND v_auth_exec THEN 'PASS' ELSE 'FAIL' END,
        'detail',      format('oid=%s | anon_can_run=%s | auth_can_run=%s', COALESCE(v_proc_oid::text, 'null'), v_anon_exec, v_auth_exec)
    ));

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'grants',
        'check_name',  'record_target_yield pins search_path without pg_temp',
        'status',      CASE WHEN v_search_path_pinned THEN 'PASS' ELSE 'FAIL' END,
        'detail',      CASE WHEN v_search_path_pinned THEN 'Pinned search_path present' ELSE 'Missing or unsafe search_path' END
    ));

    -- Snapshot target_queue row before subtransaction tests
    IF v_target_id IS NOT NULL THEN
        SELECT to_jsonb(t) INTO v_before_snapshot FROM prospectiq.target_queue t WHERE t.id = v_target_id;
    END IF;

    -- 3. Simulate stranger (non-owner authenticated user)
    v_outcome := 'UNEXPECTED_ALLOW';
    BEGIN
        PERFORM set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000999","role":"authenticated"}', true);
        SET LOCAL ROLE authenticated;
        PERFORM prospectiq.record_target_yield(
            COALESCE(v_target_id, gen_random_uuid()),
            20, 2, 18, 0.9000, 2, NOW() + interval '14 days', FALSE, 8
        );
        RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            v_outcome := 'DENIED_42501';
        WHEN SQLSTATE 'P0999' THEN
            v_outcome := 'UNEXPECTED_ALLOW';
        WHEN OTHERS THEN
            v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
    END;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'stranger',
        'check_name',  'record_target_yield rejects non-owner authenticated user',
        'status',      CASE WHEN v_outcome = 'DENIED_42501' THEN 'PASS' ELSE 'FAIL' END,
        'detail',      v_outcome
    ));

    -- 4. Simulate anon caller
    v_outcome := 'UNEXPECTED_ALLOW';
    BEGIN
        PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
        SET LOCAL ROLE anon;
        PERFORM prospectiq.record_target_yield(
            COALESCE(v_target_id, gen_random_uuid()),
            20, 2, 18, 0.9000, 2, NOW() + interval '14 days', FALSE, 8
        );
        RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            v_outcome := 'DENIED_42501';
        WHEN SQLSTATE 'P0999' THEN
            v_outcome := 'UNEXPECTED_ALLOW';
        WHEN OTHERS THEN
            v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
    END;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
        'check_group', 'anon',
        'check_name',  'record_target_yield rejects anon caller',
        'status',      CASE WHEN v_outcome = 'DENIED_42501' THEN 'PASS' ELSE 'FAIL' END,
        'detail',      v_outcome
    ));

    -- 5. Simulate Owner caller and roll back subtransaction cleanly
    IF v_owner_id IS NOT NULL AND v_target_id IS NOT NULL THEN
        v_outcome := 'NOT_RUN';
        BEGIN
            PERFORM set_config(
                'request.jwt.claims',
                jsonb_build_object('sub', v_owner_id, 'role', 'authenticated')::text,
                true
            );
            SET LOCAL ROLE authenticated;
            PERFORM prospectiq.record_target_yield(
                v_target_id, 20, 15, 5, 0.2500, 0, NULL, FALSE, 4
            );
            v_outcome := 'ALLOWED_AND_ROLLED_BACK';
            RAISE EXCEPTION '__VERIFY_ROLLBACK__' USING ERRCODE = 'P0999';
        EXCEPTION
            WHEN SQLSTATE 'P0999' THEN
                NULL;
            WHEN OTHERS THEN
                v_outcome := 'ERR_' || SQLSTATE || ': ' || SQLERRM;
        END;

        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'owner',
            'check_name',  'record_target_yield succeeds for Owner JWT and rolls back cleanly',
            'status',      CASE WHEN v_outcome = 'ALLOWED_AND_ROLLED_BACK' THEN 'PASS' ELSE 'FAIL' END,
            'detail',      v_outcome
        ));

        SELECT to_jsonb(t) INTO v_after_snapshot FROM prospectiq.target_queue t WHERE t.id = v_target_id;
        v_results := v_results || jsonb_build_array(jsonb_build_object(
            'check_group', 'cleanup',
            'check_name',  'target_queue row unchanged after verify',
            'status',      CASE WHEN v_before_snapshot = v_after_snapshot THEN 'PASS' ELSE 'FAIL' END,
            'detail',      CASE WHEN v_before_snapshot = v_after_snapshot THEN 'Zero persisted mutations' ELSE 'Row mutated unexpectedly' END
        ));
    END IF;

    PERFORM set_config('app.adaptive_verify_results', v_results::text, false);
END;
$verify$;

SELECT
    row_number() OVER () AS step,
    r.check_group,
    r.check_name,
    r.status,
    r.detail
FROM jsonb_to_recordset(
    COALESCE(NULLIF(current_setting('app.adaptive_verify_results', true), ''), '[]')::jsonb
) AS r(check_group TEXT, check_name TEXT, status TEXT, detail TEXT);
