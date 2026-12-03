-- ============================================================================
-- READ-ONLY PRE-FLIGHT INSPECTION — SAFE TO RUN ON SHARED-APPS
-- File: proposals/01_shared_db_preflight.sql
-- Target Project: shared-apps (https://hlxkgikqmljthjsbhzhq.supabase.co)
-- Target Schema:  prospectiq.* ONLY (strictly read-only SELECT queries)
--
-- SHARED-DATABASE WARNING:
--   `shared-apps` is shared with Cadence (public signup via email, Google,
--   and GitHub). This script performs ZERO writes, ZERO DDL, and ZERO edits
--   to any schema (neither `prospectiq`, `cadence`, `public`, nor `auth`).
--
-- Run this BEFORE applying proposals/01_shared_db_rpc_hardening.sql and save
-- the output as your pre-change audit record.
-- ============================================================================

-- 1. Current functions, owners, SECURITY DEFINER flags, search_path, and full SQL bodies
SELECT
    n.nspname                                       AS schema_name,
    p.proname                                       AS function_name,
    pg_get_function_identity_arguments(p.oid)       AS arguments,
    pg_get_userbyid(p.proowner)                     AS owner_role,
    p.prosecdef                                     AS is_security_definer,
    p.proconfig                                     AS function_config,
    pg_get_functiondef(p.oid)                       AS current_definition
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'prospectiq'
ORDER BY p.proname, p.oid;

-- 2. Current EXECUTE grants per role on every function in `prospectiq`
SELECT
    n.nspname                                       AS schema_name,
    p.proname                                       AS function_name,
    pg_get_function_identity_arguments(p.oid)       AS arguments,
    has_function_privilege('public',        p.oid, 'EXECUTE') AS public_execute,
    has_function_privilege('anon',          p.oid, 'EXECUTE') AS anon_execute,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_execute,
    has_function_privilege('service_role',  p.oid, 'EXECUTE') AS service_role_execute,
    p.proacl                                        AS raw_acl
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'prospectiq'
ORDER BY p.proname, p.oid;

-- 3. Current schema USAGE grants on `prospectiq`
SELECT
    r.rolname                                               AS role_name,
    has_schema_privilege(r.oid, 'prospectiq', 'USAGE')      AS has_schema_usage,
    has_schema_privilege(r.oid, 'prospectiq', 'CREATE')     AS has_schema_create
FROM pg_roles r
WHERE r.rolname IN ('anon', 'authenticated', 'service_role', 'authenticator', 'postgres')
UNION ALL
SELECT
    'PUBLIC'                                                AS role_name,
    has_schema_privilege('public', 'prospectiq', 'USAGE')   AS has_schema_usage,
    has_schema_privilege('public', 'prospectiq', 'CREATE')  AS has_schema_create
ORDER BY role_name;

-- 4. RLS status and active policies on all tables in `prospectiq`
SELECT
    c.relname                                       AS table_name,
    c.relrowsecurity                                AS rls_enabled,
    c.relforcerowsecurity                           AS rls_forced,
    pol.policyname,
    pol.cmd                                         AS command,
    pol.roles,
    pol.qual                                        AS using_expr,
    pol.with_check                                  AS with_check_expr
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_policies pol
       ON pol.schemaname = n.nspname
      AND pol.tablename = c.relname
WHERE n.nspname = 'prospectiq'
  AND c.relkind IN ('r', 'p')
ORDER BY c.relname, pol.policyname;

-- 5. Confirm Owner UUID is set in `prospectiq.app_config` (never prints secret tokens)
--    and verify which `prospectiq` tables are in `supabase_realtime` publication
SELECT
    key,
    (value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') AS is_valid_uuid,
    updated_at
FROM prospectiq.app_config
WHERE key = 'owner_user_id';

SELECT
    pubname,
    schemaname,
    tablename
FROM pg_publication_tables
WHERE schemaname = 'prospectiq'
ORDER BY pubname, tablename;

-- 6. Cross-schema dependency check: prove NO object in `cadence` (or `public`) depends on `prospectiq`
SELECT
    dep_ns.nspname  AS dependent_schema,
    dep_cls.relname AS dependent_object,
    ref_ns.nspname  AS referenced_schema,
    ref_cls.relname AS referenced_object,
    d.deptype
FROM pg_depend d
JOIN pg_class ref_cls ON ref_cls.oid = d.refobjid
JOIN pg_namespace ref_ns ON ref_ns.oid = ref_cls.relnamespace
JOIN pg_class dep_cls ON dep_cls.oid = d.objid
JOIN pg_namespace dep_ns ON dep_ns.oid = dep_cls.relnamespace
WHERE ref_ns.nspname = 'prospectiq'
  AND dep_ns.nspname <> 'prospectiq';
