-- ============================================================================
-- ADDITIVE MIGRATION PROPOSAL — TARGET QUEUE YIELD TELEMETRY
-- File: proposals/03_adaptive_queue_telemetry.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (zero public.*, cadence.*, or auth.* edits)
--
-- SHARED-DATABASE WARNING:
--   This Supabase project (`shared-apps`) is co-hosted with Cadence. Review
--   this proposal before applying in the Supabase SQL Editor. All changes
--   here are strictly additive on `prospectiq.target_queue`, preserve existing
--   Owner-UUID RLS, keep `prospectiq.advance_target_cursor(...)` untouched, and
--   use the hardened `prospectiq.assert_owner_rpc_access()` guard.
--
-- APPLY ORDER:
--   1. Run this file in Supabase SQL Editor.
--   2. Run `proposals/03_adaptive_queue_postverify.sql` to verify columns,
--      grants, stranger/anon rejection, and rollback-safe Owner execution.
-- ============================================================================

BEGIN;

-- 1. Additively extend `prospectiq.target_queue` with duplicate-yield telemetry
ALTER TABLE prospectiq.target_queue
    ADD COLUMN IF NOT EXISTS last_discovered_count  INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS last_inserted_count    INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS last_duplicate_count   INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS last_duplicate_rate    NUMERIC(5,4),
    ADD COLUMN IF NOT EXISTS consecutive_low_yield  INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS cooldown_until         TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS exhausted              BOOLEAN NOT NULL DEFAULT FALSE;

-- Bump default batch size for future inserts to 20 results (same 1 SerpApi credit)
ALTER TABLE prospectiq.target_queue
    ALTER COLUMN max_results_per_run SET DEFAULT 20;

-- Supporting index for adaptive queue ranking (non-exhausted, ready targets first)
CREATE INDEX IF NOT EXISTS idx_target_queue_adaptive
    ON prospectiq.target_queue (
        enabled,
        exhausted,
        cooldown_until,
        priority ASC,
        last_scraped_at ASC NULLS FIRST
    );

-- 2. Owner-gated RPC to record per-target duplicate yield & cooldown state
CREATE OR REPLACE FUNCTION prospectiq.record_target_yield(
    p_target_id             UUID,
    p_discovered            INTEGER DEFAULT 0,
    p_inserted              INTEGER DEFAULT 0,
    p_duplicates            INTEGER DEFAULT 0,
    p_duplicate_rate        NUMERIC DEFAULT 0,
    p_consecutive_low_yield INTEGER DEFAULT 0,
    p_cooldown_until        TIMESTAMPTZ DEFAULT NULL,
    p_exhausted             BOOLEAN DEFAULT FALSE,
    p_priority              INTEGER DEFAULT 5
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, prospectiq, auth
AS $$
BEGIN
    PERFORM prospectiq.assert_owner_rpc_access();

    UPDATE prospectiq.target_queue
       SET last_discovered_count = GREATEST(COALESCE(p_discovered, 0), 0),
           last_inserted_count   = GREATEST(COALESCE(p_inserted, 0), 0),
           last_duplicate_count  = GREATEST(COALESCE(p_duplicates, 0), 0),
           last_duplicate_rate   = LEAST(1.0000, GREATEST(0.0000, ROUND(COALESCE(p_duplicate_rate, 0)::numeric, 4))),
           consecutive_low_yield = GREATEST(COALESCE(p_consecutive_low_yield, 0), 0),
           cooldown_until        = p_cooldown_until,
           exhausted             = COALESCE(p_exhausted, FALSE),
           priority              = LEAST(10, GREATEST(1, COALESCE(p_priority, priority)))
     WHERE id = p_target_id;
END;
$$;

-- 3. Lock down EXECUTE grants strictly to authenticated (owner check inside) & service_role
REVOKE ALL ON FUNCTION prospectiq.record_target_yield(
    UUID, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TIMESTAMPTZ, BOOLEAN, INTEGER
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION prospectiq.record_target_yield(
    UUID, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TIMESTAMPTZ, BOOLEAN, INTEGER
) TO authenticated, service_role;

COMMIT;

-- ============================================================================
-- ROLLBACK REFERENCE (run only if reverting this proposal):
--   BEGIN;
--   DROP FUNCTION IF EXISTS prospectiq.record_target_yield(
--       UUID, INTEGER, INTEGER, INTEGER, NUMERIC, INTEGER, TIMESTAMPTZ, BOOLEAN, INTEGER
--   );
--   DROP INDEX IF EXISTS prospectiq.idx_target_queue_adaptive;
--   ALTER TABLE prospectiq.target_queue
--       ALTER COLUMN max_results_per_run SET DEFAULT 10,
--       DROP COLUMN IF EXISTS exhausted,
--       DROP COLUMN IF EXISTS cooldown_until,
--       DROP COLUMN IF EXISTS consecutive_low_yield,
--       DROP COLUMN IF EXISTS last_duplicate_rate,
--       DROP COLUMN IF EXISTS last_duplicate_count,
--       DROP COLUMN IF EXISTS last_inserted_count,
--       DROP COLUMN IF EXISTS last_discovered_count;
--   COMMIT;
-- ============================================================================
