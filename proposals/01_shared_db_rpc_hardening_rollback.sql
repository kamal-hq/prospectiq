-- ============================================================================
-- ROLLBACK SCRIPT FOR proposals/01_shared_db_rpc_hardening.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY
--
-- SHARED-DATABASE WARNING:
--   Must be checked against Cadence before applying.
--   WARNING: Rolling back restores the vulnerable `current_user` guard in the
--   3 SECURITY DEFINER RPCs. Use ONLY as an emergency rollback if an unexpected
--   issue blocks the Owner workflow, and remediate immediately afterward.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION prospectiq.is_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = prospectiq, auth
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

CREATE OR REPLACE FUNCTION prospectiq.upsert_lead(p_lead JSONB)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = prospectiq, auth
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
    IF current_user NOT IN ('postgres', 'supabase_admin') AND NOT prospectiq.is_owner() THEN
        RAISE EXCEPTION 'Forbidden: ProspectIQ owner authentication required'
            USING ERRCODE = '42501';
    END IF;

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
        v_place_id, v_business_name, v_city, v_industry,
        NULLIF(p_lead->>'phone', ''), NULLIF(p_lead->>'address', ''),
        (p_lead->>'rating')::numeric(2,1), COALESCE((p_lead->>'reviews_count')::integer, 0),
        COALESCE(NULLIF(p_lead->>'business_status', ''), 'OPERATIONAL'),
        COALESCE((p_lead->>'is_franchise')::boolean, FALSE),
        COALESCE(NULLIF(p_lead->>'website_status', ''), 'NO_WEBSITE'),
        NULLIF(p_lead->>'website_url', ''), v_root_domain, NULLIF(p_lead->>'http_status', ''),
        (p_lead->>'has_ssl')::boolean, (p_lead->>'is_mobile_friendly')::boolean,
        NULLIF(p_lead->>'cms_platform', ''), (p_lead->>'has_analytics')::boolean,
        (p_lead->>'has_meta_pixel')::boolean, (p_lead->>'load_time_ms')::integer,
        NULLIF(p_lead->>'email', ''), COALESCE(NULLIF(p_lead->>'email_status', ''), 'NOT_ATTEMPTED'),
        (p_lead->>'email_mx_valid')::boolean, v_secondary_emails,
        NULLIF(p_lead->>'linkedin', ''), NULLIF(p_lead->>'instagram', ''),
        NULLIF(p_lead->>'facebook', ''), NULLIF(p_lead->>'twitter', ''),
        COALESCE(NULLIF(p_lead->>'social_status', ''), 'NOT_ATTEMPTED'),
        COALESCE((p_lead->>'opportunity_score')::integer, 0),
        COALESCE(NULLIF(p_lead->>'pitch_tier', ''), 'COLD'),
        COALESCE(NULLIF(p_lead->>'pitch_angle', ''), 'ESTABLISHED'),
        NULLIF(p_lead->>'pitch_summary', ''),
        COALESCE(NULLIF(p_lead->>'outreach_status', ''), 'NEW'),
        COALESCE(p_lead->>'outreach_notes', ''), v_scrape_job_id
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
        email_status       = CASE WHEN EXCLUDED.email IS NOT NULL THEN EXCLUDED.email_status ELSE prospectiq.leads.email_status END,
        email_mx_valid     = COALESCE(EXCLUDED.email_mx_valid, prospectiq.leads.email_mx_valid),
        secondary_emails   = CASE WHEN jsonb_array_length(EXCLUDED.secondary_emails) > 0 THEN EXCLUDED.secondary_emails ELSE prospectiq.leads.secondary_emails END,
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

CREATE OR REPLACE FUNCTION prospectiq.check_and_increment_quota(
    p_month_key     TEXT,
    p_provider      TEXT,
    p_monthly_limit INTEGER
)
RETURNS TABLE (allowed BOOLEAN, calls_used INTEGER, monthly_limit INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = prospectiq, auth
AS $$
DECLARE
    v_used  INTEGER;
    v_limit INTEGER;
BEGIN
    IF current_user NOT IN ('postgres', 'supabase_admin') AND NOT prospectiq.is_owner() THEN
        RAISE EXCEPTION 'Forbidden: ProspectIQ owner authentication required'
            USING ERRCODE = '42501';
    END IF;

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

CREATE OR REPLACE FUNCTION prospectiq.advance_target_cursor(
    p_target_id   UUID,
    p_leads_found INTEGER DEFAULT 0,
    p_page_step   INTEGER DEFAULT 20
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = prospectiq, auth
AS $$
BEGIN
    IF current_user NOT IN ('postgres', 'supabase_admin') AND NOT prospectiq.is_owner() THEN
        RAISE EXCEPTION 'Forbidden: ProspectIQ owner authentication required'
            USING ERRCODE = '42501';
    END IF;

    UPDATE prospectiq.target_queue
       SET next_page_offset  = next_page_offset + GREATEST(p_page_step, 0),
           total_leads_found = total_leads_found + GREATEST(p_leads_found, 0),
           last_scraped_at   = NOW()
     WHERE id = p_target_id;
END;
$$;

DROP FUNCTION IF EXISTS prospectiq.assert_owner_rpc_access();
REVOKE ALL ON FUNCTION prospectiq.is_owner() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.upsert_lead(JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION prospectiq.advance_target_cursor(UUID, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION prospectiq.is_owner() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.upsert_lead(JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION prospectiq.advance_target_cursor(UUID, INTEGER, INTEGER) TO authenticated, service_role;
GRANT USAGE ON SCHEMA prospectiq TO anon, authenticated, service_role;

COMMIT;
