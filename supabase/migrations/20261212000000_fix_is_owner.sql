-- 20261212000000_fix_is_owner.sql
-- SECURITY FIX: public.is_owner() returned TRUE for every signed-in user.
--
-- The previous definition (20261020000001_team_messages_admin_moderation.sql)
-- treated `current_user IN ('postgres', 'service_role', 'supabase_admin')` as
-- "admin". But is_owner() is SECURITY DEFINER, and inside a SECURITY DEFINER
-- function current_user is always the function's owner (postgres). The check was
-- therefore always true, and every RLS policy and RPC guarded by is_owner() let
-- any caller through. Most seriously, trg_enforce_profile_immutability allowed a
-- caller to set their own profiles.role to 'owner' with a single API request.
--
-- The new definition grants owner rights only to:
--   1. API requests made with the service-role key (Next.js API routes, scripts).
--   2. Direct database sessions (SQL Editor, psql, pg_cron, migrations): no API
--      JWT is present at all, and the role that logged in (session_user, which
--      SECURITY DEFINER does not change) is a database administrator. Every
--      PostgREST, Realtime and Storage request carries JWT claims, so it can never
--      match this branch.
--   3. A signed-in user whose profile role is 'owner'.

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
    SELECT (
        -- 1. Service-role API requests
        COALESCE(auth.role(), '') = 'service_role'
        -- 2. Direct administrator database sessions (no API JWT at all)
        OR (
            COALESCE(current_setting('request.jwt.claims', true), '') = ''
            AND COALESCE(current_setting('request.jwt.claim.role', true), '') = ''
            AND session_user IN ('postgres', 'supabase_admin')
        )
        -- 3. Signed-in owner
        OR COALESCE(public.get_current_user_role() = 'owner', false)
    );
$$;

-- Self-check: abort the migration if a non-owner API user would still pass.
DO $$
DECLARE
    v_ok BOOLEAN;
BEGIN
    -- Simulate a PostgREST request from a signed-in user who has no owner profile.
    PERFORM set_config(
        'request.jwt.claims',
        json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
        true
    );
    v_ok := public.is_owner();
    PERFORM set_config('request.jwt.claims', '', true);

    IF v_ok THEN
        RAISE EXCEPTION 'is_owner() still returns TRUE for a non-owner user; aborting migration.';
    END IF;
END $$;
