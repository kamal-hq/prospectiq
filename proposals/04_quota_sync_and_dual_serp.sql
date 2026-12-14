-- ============================================================================
-- ADDITIVE MIGRATION PROPOSAL — QUOTA ACCURACY, REFUNDS & DUAL SERPAPI SYNC
-- File: proposals/04_quota_sync_and_dual_serp.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.*, cadence.*, or auth.* edits)
--
-- SHARED-DATABASE WARNING:
--   This Supabase project (`shared-apps`) is co-hosted with Cadence. Review
--   this proposal before applying in the Supabase SQL Editor. All changes
--   here are strictly additive/isolated on `prospectiq.api_quotas` and enforce
--   `prospectiq.assert_owner_rpc_access()` + pinned `search_path`.
--
-- WHAT THIS FIXES:
--   1. Adds `reset_at` (actual provider renewal date) and `metadata` JSONB
--      (per-key SerpApi balances + manual reserve) to `prospectiq.api_quotas`.
--   2. Fixes `LEAST(q.monthly_limit, p_monthly_limit)` in
--      `prospectiq.check_and_increment_quota` so raising SerpApi 250 -> 500
--      takes effect cleanly instead of staying capped at 250.
--   3. Adds Owner-gated `prospectiq.decrement_api_quota` (for unbilled refunds:
--      Hunter 0-email, SerpApi Cached/429, Brave HTTP error) and
--      `prospectiq.sync_api_quota` (for 0-credit live account sync).
--   4. Reconciles 2026-12 usage to match your actual provider dashboards
--      (SerpApi 29/500, Hunter 39/50, Brave 3/1000).
--
-- APPLY ORDER:
--   1. Run this file in Supabase SQL Editor.
--   2. Run `proposals/04_quota_sync_postverify.sql` to verify every row PASS.
-- ============================================================================

BEGIN;

-- 1. Additively extend `prospectiq.api_quotas`
ALTER TABLE prospectiq.api_quotas
    ADD COLUMN IF NOT EXISTS reset_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS metadata JSONB NOT NULL DEFAULT '{}'::jsonb;

-- 2. Upgrade `prospectiq.check_and_increment_quota` so limit upgrades (250 -> 500) apply cleanly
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
    ON CONFLICT (month_key, provider) DO UPDATE
       SET monthly_limit = GREATEST(prospectiq.api_quotas.monthly_limit, EXCLUDED.monthly_limit),
           updated_at    = NOW();

    SELECT q.calls_used, GREATEST(q.monthly_limit, p_monthly_limit)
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

-- 3. Owner-gated RPC to refund unbilled API attempts (floored at 0)
CREATE OR REPLACE FUNCTION prospectiq.decrement_api_quota(
    p_month_key TEXT,
    p_provider  TEXT,
    p_amount    INTEGER DEFAULT 1
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
DECLARE
    v_new_used INTEGER := 0;
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    UPDATE prospectiq.api_quotas
       SET calls_used = GREATEST(0, prospectiq.api_quotas.calls_used - GREATEST(COALESCE(p_amount, 1), 0)),
           updated_at = NOW()
     WHERE month_key = p_month_key
       AND provider  = p_provider
    RETURNING prospectiq.api_quotas.calls_used INTO v_new_used;

    RETURN COALESCE(v_new_used, 0);
END;
$$;

-- 4. Owner-gated RPC to sync authoritative 0-credit live balances
CREATE OR REPLACE FUNCTION prospectiq.sync_api_quota(
    p_month_key     TEXT,
    p_provider      TEXT,
    p_calls_used    INTEGER,
    p_monthly_limit INTEGER,
    p_reset_at      TIMESTAMPTZ DEFAULT NULL,
    p_metadata      JSONB DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    INSERT INTO prospectiq.api_quotas (
        month_key,
        provider,
        calls_used,
        monthly_limit,
        reset_at,
        metadata,
        updated_at
    )
    VALUES (
        p_month_key,
        p_provider,
        GREATEST(COALESCE(p_calls_used, 0), 0),
        GREATEST(COALESCE(p_monthly_limit, 1), 1),
        p_reset_at,
        COALESCE(p_metadata, '{}'::jsonb),
        NOW()
    )
    ON CONFLICT (month_key, provider) DO UPDATE
       SET calls_used    = GREATEST(COALESCE(EXCLUDED.calls_used, 0), 0),
           monthly_limit = GREATEST(COALESCE(EXCLUDED.monthly_limit, 1), 1),
           reset_at      = COALESCE(EXCLUDED.reset_at, prospectiq.api_quotas.reset_at),
           metadata      = CASE
                               WHEN p_metadata IS NOT NULL THEN EXCLUDED.metadata
                               ELSE prospectiq.api_quotas.metadata
                           END,
           updated_at    = NOW();
END;
$$;

-- 5. Enforce least-privilege EXECUTE grants (never PUBLIC or anon)
REVOKE ALL ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION prospectiq.check_and_increment_quota(TEXT, TEXT, INTEGER) TO authenticated, service_role;

REVOKE ALL ON FUNCTION prospectiq.decrement_api_quota(TEXT, TEXT, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION prospectiq.decrement_api_quota(TEXT, TEXT, INTEGER) TO authenticated, service_role;

REVOKE ALL ON FUNCTION prospectiq.sync_api_quota(TEXT, TEXT, INTEGER, INTEGER, TIMESTAMPTZ, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION prospectiq.sync_api_quota(TEXT, TEXT, INTEGER, INTEGER, TIMESTAMPTZ, JSONB) TO authenticated, service_role;

-- 6. Immediate December 2026 reconciliation to match real provider dashboards
INSERT INTO prospectiq.api_quotas (month_key, provider, calls_used, monthly_limit, reset_at, metadata, updated_at)
VALUES
    (
        '2026-12',
        'serpapi',
        29,
        500,
        '2027-01-03T00:00:00Z'::timestamptz,
        '{"manual_reserve":50,"auto_cap":450,"keys":{"key1":{"used":29,"limit":250,"left":221,"renewal_day":3},"key2":{"used":0,"limit":250,"left":250,"renewal_day":8}}}'::jsonb,
        NOW()
    ),
    (
        '2026-12',
        'hunter',
        39,
        50,
        '2026-12-23T09:14:00Z'::timestamptz,
        '{"available":11,"refund_unbilled":true}'::jsonb,
        NOW()
    ),
    (
        '2026-12',
        'brave',
        3,
        1000,
        '2027-01-01T00:00:00Z'::timestamptz,
        '{"auto_cap":990}'::jsonb,
        NOW()
    )
ON CONFLICT (month_key, provider) DO UPDATE
   SET calls_used    = EXCLUDED.calls_used,
       monthly_limit = EXCLUDED.monthly_limit,
       reset_at      = EXCLUDED.reset_at,
       metadata      = EXCLUDED.metadata,
       updated_at    = NOW();

COMMIT;

-- ============================================================================
-- ROLLBACK REFERENCE (run only if reverting this proposal):
--   BEGIN;
--   DROP FUNCTION IF EXISTS prospectiq.sync_api_quota(TEXT, TEXT, INTEGER, INTEGER, TIMESTAMPTZ, JSONB);
--   DROP FUNCTION IF EXISTS prospectiq.decrement_api_quota(TEXT, TEXT, INTEGER);
--   ALTER TABLE prospectiq.api_quotas
--       DROP COLUMN IF EXISTS metadata,
--       DROP COLUMN IF EXISTS reset_at;
--   COMMIT;
-- ============================================================================
