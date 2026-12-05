-- ============================================================================
-- PROPOSAL ONLY — DO NOT APPLY AUTOMATICALLY
-- File: proposals/01_shared_db_rpc_hardening.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.* or cadence.* edits)
--
-- SHARED-DATABASE WARNING:
--   This Supabase project (`shared-apps`) is shared with Cadence, which has
--   PUBLIC user signup (email, Google, GitHub). Every proposal in this file
--   MUST be checked against Cadence (and any other project sharing this
--   database) before applying.
--
-- WHAT THIS FIXES (CRITICAL — Finding F-07):
--   In supabase/prospectiq_schema.sql, the 3 SECURITY DEFINER RPCs
--   (`upsert_lead`, `check_and_increment_quota`, `advance_target_cursor`) use:
--       IF current_user NOT IN ('postgres', 'supabase_admin')
--          AND NOT prospectiq.is_owner() THEN ...
--   Because these functions are SECURITY DEFINER owned by `postgres`,
--   PostgreSQL sets `current_user = 'postgres'` inside the function body
--   for EVERY caller — including any stranger who signs up via Cadence!
--   That short-circuits the IF condition to FALSE and completely bypasses
--   `prospectiq.is_owner()`, letting any Cadence authenticated user invoke
--   all 3 RPCs via PostgREST (`Content-Profile: prospectiq`).
--
-- HOW THIS FIXES IT:
--   1. Adds helper `prospectiq.is_owner_or_admin_context()` that checks:
--        - `prospectiq.is_owner()` (Owner JWT via auth.uid() vs app_config), OR
--        - PostgREST `service_role` claim, OR
--        - Direct SQL Editor superuser (`session_user IN ('postgres', 'supabase_admin')`
--          AND no PostgREST JWT claims present).
--      Any non-owner `authenticated` user (e.g. Cadence signup) or `anon` user
--      always has `session_user = 'authenticator'` and non-owner JWT claims,
--      so all 3 RPCs fail closed with SQLSTATE 42501.
--   2. Hardens `SET search_path = pg_catalog, prospectiq, auth` on all 4
--      SECURITY DEFINER functions to prevent `pg_temp` shadowing.
--   3. Explicitly revokes EXECUTE from PUBLIC and anon on all 4 functions.
-- ============================================================================

BEGIN;

-- 1. Harden `prospectiq.is_owner()` search_path (`pg_catalog` first, no `pg_temp`)
CREATE OR REPLACE FUNCTION prospectiq.is_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
           SELECT 1
           FROM prospectiq.app_config cfg
           WHERE cfg.key = 'owner_user_id'
             AND cfg.value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND auth.uid() = cfg.value::uuid
       );
$$;

-- 2. Fail-closed caller context helper for SECURITY DEFINER RPCs.
--    Uses `session_user` + verified PostgREST JWT claims (NEVER `current_user`,
--    which switches to the function owner inside SECURITY DEFINER functions!).
CREATE OR REPLACE FUNCTION prospectiq.assert_owner_rpc_access()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
DECLARE
    v_raw_claims TEXT := NULLIF(current_setting('request.jwt.claims', true), '');
    v_jwt_role   TEXT := COALESCE(
        CASE WHEN v_raw_claims IS NOT NULL THEN (v_raw_claims::jsonb ->> 'role') ELSE NULL END,
        ''
    );
    v_direct_superuser BOOLEAN := (
        session_user IN ('postgres', 'supabase_admin')
        AND v_raw_claims IS NULL
    );
BEGIN
    IF prospectiq.is_owner() THEN
        RETURN;
    END IF;

    IF v_direct_superuser OR v_jwt_role = 'service_role' THEN
        RETURN;
    END IF;

    RAISE EXCEPTION 'Forbidden: ProspectIQ owner authentication required'
        USING ERRCODE = '42501';
END;
$$;

-- 3. Patch `prospectiq.upsert_lead(JSONB)` with fail-closed guard & hardened search_path
CREATE OR REPLACE FUNCTION prospectiq.upsert_lead(p_lead JSONB)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
DECLARE
    v_place_id          TEXT := NULLIF(trim(p_lead->>'place_id'), '');
    v_business_name     TEXT := trim(p_lead->>'business_name');
    v_city              TEXT := trim(p_lead->>'city');
    v_industry          TEXT := trim(p_lead->>'industry');
    v_root_domain       TEXT := NULLIF(lower(trim(p_lead->>'root_domain')), '');
    v_secondary_emails  JSONB := COALESCE(p_lead->'secondary_emails', '[]'::jsonb);
    v_scrape_job_id     UUID := CASE
                                    WHEN NULLIF(trim(p_lead->>'scrape_job_id'), '') IS NOT NULL
                                    THEN (p_lead->>'scrape_job_id')::uuid
                                    ELSE NULL
                                END;
    v_existing_id       UUID;
    v_inserted          BOOLEAN;
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    -- 1. Prevent inserting a distinct business that duplicates an existing root_domain
    IF v_root_domain IS NOT NULL THEN
        SELECT id INTO v_existing_id
        FROM prospectiq.leads
        WHERE lower(root_domain) = v_root_domain
          AND NOT (
              (lower(business_name) = lower(v_business_name) AND lower(city) = lower(v_city))
              OR (v_place_id IS NOT NULL AND place_id = v_place_id)
          )
        LIMIT 1;

        IF v_existing_id IS NOT NULL THEN
            RETURN 'skipped_domain_dup';
        END IF;
    END IF;

    -- 2. If place_id already exists under a renamed GBP listing, update that row in place
    IF v_place_id IS NOT NULL THEN
        SELECT id INTO v_existing_id
        FROM prospectiq.leads
        WHERE place_id = v_place_id
        LIMIT 1;

        IF v_existing_id IS NOT NULL THEN
            UPDATE prospectiq.leads SET
                phone              = COALESCE(NULLIF(p_lead->>'phone', ''), phone),
                address            = COALESCE(NULLIF(p_lead->>'address', ''), address),
                rating             = COALESCE((p_lead->>'rating')::numeric(2,1), rating),
                reviews_count      = GREATEST(COALESCE((p_lead->>'reviews_count')::integer, 0), reviews_count),
                business_status    = COALESCE(NULLIF(p_lead->>'business_status', ''), business_status),
                is_franchise       = COALESCE((p_lead->>'is_franchise')::boolean, is_franchise),
                website_status     = COALESCE(NULLIF(p_lead->>'website_status', ''), website_status),
                website_url        = COALESCE(NULLIF(p_lead->>'website_url', ''), website_url),
                root_domain        = COALESCE(v_root_domain, root_domain),
                http_status        = COALESCE(NULLIF(p_lead->>'http_status', ''), http_status),
                has_ssl            = COALESCE((p_lead->>'has_ssl')::boolean, has_ssl),
                is_mobile_friendly = COALESCE((p_lead->>'is_mobile_friendly')::boolean, is_mobile_friendly),
                cms_platform       = COALESCE(NULLIF(p_lead->>'cms_platform', ''), cms_platform),
                has_analytics      = COALESCE((p_lead->>'has_analytics')::boolean, has_analytics),
                has_meta_pixel     = COALESCE((p_lead->>'has_meta_pixel')::boolean, has_meta_pixel),
                load_time_ms       = COALESCE((p_lead->>'load_time_ms')::integer, load_time_ms),
                email              = COALESCE(NULLIF(p_lead->>'email', ''), email),
                email_status       = CASE
                                         WHEN NULLIF(p_lead->>'email', '') IS NOT NULL
                                         THEN COALESCE(NULLIF(p_lead->>'email_status', ''), email_status)
                                         ELSE email_status
                                     END,
                email_mx_valid     = COALESCE((p_lead->>'email_mx_valid')::boolean, email_mx_valid),
                secondary_emails   = CASE
                                         WHEN jsonb_array_length(v_secondary_emails) > 0
                                         THEN v_secondary_emails
                                         ELSE secondary_emails
                                     END,
                linkedin           = COALESCE(NULLIF(p_lead->>'linkedin', ''), linkedin),
                instagram          = COALESCE(NULLIF(p_lead->>'instagram', ''), instagram),
                facebook           = COALESCE(NULLIF(p_lead->>'facebook', ''), facebook),
                twitter            = COALESCE(NULLIF(p_lead->>'twitter', ''), twitter),
                social_status      = CASE
                                         WHEN NULLIF(p_lead->>'linkedin', '') IS NOT NULL
                                           OR NULLIF(p_lead->>'instagram', '') IS NOT NULL
                                           OR NULLIF(p_lead->>'facebook', '') IS NOT NULL
                                           OR NULLIF(p_lead->>'twitter', '') IS NOT NULL
                                         THEN COALESCE(NULLIF(p_lead->>'social_status', ''), social_status)
                                         ELSE social_status
                                     END,
                opportunity_score  = COALESCE((p_lead->>'opportunity_score')::integer, opportunity_score),
                pitch_tier         = COALESCE(NULLIF(p_lead->>'pitch_tier', ''), pitch_tier),
                pitch_angle        = COALESCE(NULLIF(p_lead->>'pitch_angle', ''), pitch_angle),
                pitch_summary      = COALESCE(NULLIF(p_lead->>'pitch_summary', ''), pitch_summary),
                scrape_job_id      = COALESCE(v_scrape_job_id, scrape_job_id),
                last_enriched_at   = NOW()
            WHERE id = v_existing_id;
            RETURN 'updated';
        END IF;
    END IF;

    -- 3. Insert or update on (business_name, city) conflict
    INSERT INTO prospectiq.leads (
        place_id, business_name, city, industry, phone, address,
        rating, reviews_count, business_status, is_franchise,
        website_status, website_url, root_domain, http_status,
        has_ssl, is_mobile_friendly, cms_platform, has_analytics, has_meta_pixel, load_time_ms,
        email, email_status, email_mx_valid, secondary_emails,
        linkedin, instagram, facebook, twitter, social_status,
        opportunity_score, pitch_tier, pitch_angle, pitch_summary,
        outreach_status, outreach_notes, scrape_job_id
    ) VALUES (
        v_place_id,
        v_business_name,
        v_city,
        v_industry,
        NULLIF(p_lead->>'phone', ''),
        NULLIF(p_lead->>'address', ''),
        (p_lead->>'rating')::numeric(2,1),
        COALESCE((p_lead->>'reviews_count')::integer, 0),
        COALESCE(NULLIF(p_lead->>'business_status', ''), 'OPERATIONAL'),
        COALESCE((p_lead->>'is_franchise')::boolean, FALSE),
        COALESCE(NULLIF(p_lead->>'website_status', ''), 'NO_WEBSITE'),
        NULLIF(p_lead->>'website_url', ''),
        v_root_domain,
        NULLIF(p_lead->>'http_status', ''),
        (p_lead->>'has_ssl')::boolean,
        (p_lead->>'is_mobile_friendly')::boolean,
        NULLIF(p_lead->>'cms_platform', ''),
        (p_lead->>'has_analytics')::boolean,
        (p_lead->>'has_meta_pixel')::boolean,
        (p_lead->>'load_time_ms')::integer,
        NULLIF(p_lead->>'email', ''),
        COALESCE(NULLIF(p_lead->>'email_status', ''), 'NOT_ATTEMPTED'),
        (p_lead->>'email_mx_valid')::boolean,
        v_secondary_emails,
        NULLIF(p_lead->>'linkedin', ''),
        NULLIF(p_lead->>'instagram', ''),
        NULLIF(p_lead->>'facebook', ''),
        NULLIF(p_lead->>'twitter', ''),
        COALESCE(NULLIF(p_lead->>'social_status', ''), 'NOT_ATTEMPTED'),
        COALESCE((p_lead->>'opportunity_score')::integer, 0),
        COALESCE(NULLIF(p_lead->>'pitch_tier', ''), 'COLD'),
        COALESCE(NULLIF(p_lead->>'pitch_angle', ''), 'ESTABLISHED'),
        NULLIF(p_lead->>'pitch_summary', ''),
        COALESCE(NULLIF(p_lead->>'outreach_status', ''), 'NEW'),
        COALESCE(p_lead->>'outreach_notes', ''),
        v_scrape_job_id
    )
    ON CONFLICT (business_name, city) DO UPDATE SET
        place_id           = COALESCE(EXCLUDED.place_id, prospectiq.leads.place_id),
        phone              = COALESCE(EXCLUDED.phone, prospectiq.leads.phone),
        address            = COALESCE(EXCLUDED.address, prospectiq.leads.address),
        rating             = COALESCE(EXCLUDED.rating, prospectiq.leads.rating),
        reviews_count      = GREATEST(EXCLUDED.reviews_count, prospectiq.leads.reviews_count),
        business_status    = EXCLUDED.business_status,
        is_franchise       = EXCLUDED.is_franchise,
        website_status     = EXCLUDED.website_status,
        website_url        = COALESCE(EXCLUDED.website_url, prospectiq.leads.website_url),
        root_domain        = COALESCE(EXCLUDED.root_domain, prospectiq.leads.root_domain),
        http_status        = EXCLUDED.http_status,
        has_ssl            = COALESCE(EXCLUDED.has_ssl, prospectiq.leads.has_ssl),
        is_mobile_friendly = COALESCE(EXCLUDED.is_mobile_friendly, prospectiq.leads.is_mobile_friendly),
        cms_platform       = COALESCE(EXCLUDED.cms_platform, prospectiq.leads.cms_platform),
        has_analytics      = COALESCE(EXCLUDED.has_analytics, prospectiq.leads.has_analytics),
        has_meta_pixel     = COALESCE(EXCLUDED.has_meta_pixel, prospectiq.leads.has_meta_pixel),
        load_time_ms       = COALESCE(EXCLUDED.load_time_ms, prospectiq.leads.load_time_ms),
        email              = COALESCE(EXCLUDED.email, prospectiq.leads.email),
        email_status       = CASE
                                 WHEN EXCLUDED.email IS NOT NULL THEN EXCLUDED.email_status
                                 ELSE prospectiq.leads.email_status
                             END,
        email_mx_valid     = COALESCE(EXCLUDED.email_mx_valid, prospectiq.leads.email_mx_valid),
        secondary_emails   = CASE
                                 WHEN jsonb_array_length(EXCLUDED.secondary_emails) > 0 THEN EXCLUDED.secondary_emails
                                 ELSE prospectiq.leads.secondary_emails
                             END,
        linkedin           = COALESCE(EXCLUDED.linkedin, prospectiq.leads.linkedin),
        instagram          = COALESCE(EXCLUDED.instagram, prospectiq.leads.instagram),
        facebook           = COALESCE(EXCLUDED.facebook, prospectiq.leads.facebook),
        twitter            = COALESCE(EXCLUDED.twitter, prospectiq.leads.twitter),
        social_status      = CASE
                                 WHEN EXCLUDED.linkedin IS NOT NULL OR EXCLUDED.instagram IS NOT NULL
                                   OR EXCLUDED.facebook IS NOT NULL OR EXCLUDED.twitter IS NOT NULL
                                 THEN EXCLUDED.social_status
                                 ELSE prospectiq.leads.social_status
                             END,
        opportunity_score  = EXCLUDED.opportunity_score,
        pitch_tier         = EXCLUDED.pitch_tier,
        pitch_angle        = EXCLUDED.pitch_angle,
        pitch_summary      = EXCLUDED.pitch_summary,
        scrape_job_id      = COALESCE(EXCLUDED.scrape_job_id, prospectiq.leads.scrape_job_id),
        last_enriched_at   = NOW()
    RETURNING (xmax = 0) INTO v_inserted;

    RETURN CASE WHEN v_inserted THEN 'inserted' ELSE 'updated' END;
END;
$$;

-- 4. Patch `prospectiq.check_and_increment_quota`
CREATE OR REPLACE FUNCTION prospectiq.check_and_increment_quota(
    p_month_key     TEXT,
    p_provider      TEXT,
    p_monthly_limit INTEGER
)
RETURNS TABLE (
    allowed        BOOLEAN,
    calls_used     INTEGER,
    monthly_limit  INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
DECLARE
    v_used  INTEGER;
    v_limit INTEGER;
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    INSERT INTO prospectiq.api_quotas (month_key, provider, calls_used, monthly_limit)
    VALUES (p_month_key, p_provider, 0, p_monthly_limit)
    ON CONFLICT (month_key, provider) DO NOTHING;

    SELECT q.calls_used, LEAST(q.monthly_limit, p_monthly_limit)
      INTO v_used, v_limit
      FROM prospectiq.api_quotas q
     WHERE q.month_key = p_month_key
       AND q.provider  = p_provider
       FOR UPDATE;

    IF v_used >= v_limit THEN
        RETURN QUERY SELECT FALSE, v_used, v_limit;
        RETURN;
    END IF;

    UPDATE prospectiq.api_quotas
       SET calls_used = prospectiq.api_quotas.calls_used + 1,
           updated_at = NOW()
     WHERE month_key = p_month_key
       AND provider  = p_provider
    RETURNING prospectiq.api_quotas.calls_used INTO v_used;

    RETURN QUERY SELECT TRUE, v_used, v_limit;
END;
$$;

-- 5. Patch `prospectiq.advance_target_cursor`
CREATE OR REPLACE FUNCTION prospectiq.advance_target_cursor(
    p_target_id   UUID,
    p_leads_found INTEGER DEFAULT 0,
    p_page_step   INTEGER DEFAULT 20
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    UPDATE prospectiq.target_queue
       SET next_page_offset  = next_page_offset + GREATEST(p_page_step, 0),
           total_leads_found = total_leads_found + GREATEST(p_leads_found, 0),
           last_scraped_at   = NOW()
     WHERE id = p_target_id;
END;
$$;

-- 6. Explicit per-function privilege lockdown
--    - PUBLIC & anon get ZERO EXECUTE on all functions.
--    - `assert_owner_rpc_access()` is strictly internal (called inside the SECURITY DEFINER RPCs
--      running as `postgres`), so revoke EXECUTE from `authenticated` as well.
--    - `is_owner()` & the 3 RPCs remain executable by `authenticated` + `service_role`,
--      and fail closed internally via `assert_owner_rpc_access()` for non-owner JWTs.
REVOKE ALL ON FUNCTION prospectiq.is_owner() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.assert_owner_rpc_access() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION prospectiq.upsert_lead(JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.advance_target_cursor(UUID, INTEGER, INTEGER) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION prospectiq.is_owner() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.assert_owner_rpc_access() TO service_role;
GRANT EXECUTE ON FUNCTION prospectiq.upsert_lead(JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.advance_target_cursor(UUID, INTEGER, INTEGER) TO authenticated, service_role;

-- 7. OPTIONAL (Verify PostgREST OpenAPI/health and Cadence before uncommenting):
--    Logged-out ProspectIQ visitors make zero Supabase calls, so `anon` does not
--    need USAGE on `prospectiq`. Only apply after confirming PostgREST schema
--    introspection does not log errors when `prospectiq` is in Exposed Schemas.
-- REVOKE USAGE ON SCHEMA prospectiq FROM anon;

COMMIT;
