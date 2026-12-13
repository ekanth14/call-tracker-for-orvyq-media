-- 20261212000007_harden_security_definer.sql
-- Cosmetic security hardening to clear the low-risk Supabase advisor warnings.
--
-- This changes NO behaviour the app relies on:
--   * Trigger functions keep firing after EXECUTE is revoked — a trigger runs
--     its function regardless of the session user's EXECUTE privilege (that is
--     only checked at CREATE TRIGGER time). Revoking EXECUTE merely stops them
--     being callable as bare RPCs via PostgREST, where they are meaningless
--     anyway (they read NEW / OLD / TG_OP, which are null outside a trigger).
--   * The old 16-argument submit_call_dialog overload is dead: migration
--     20261019000001 added the 17-argument version (with p_evidence_source) that
--     the app calls, which shadowed it. Dropping it removes a duplicate RPC and
--     its "mutable search_path" warning.
--
-- Deliberately NOT revoked: is_owner(), is_strict_owner(),
-- get_current_user_role(), is_call_recording_enabled(). These are evaluated
-- inside RLS policies as the querying role, so they must stay executable by
-- `authenticated` or row-level security itself breaks. The owner-only read RPCs
-- (get_live_team_overview, get_caller_live_details, get_latest_caller_locations,
-- get_recent_activity, set_call_recording_settings) also stay callable by
-- `authenticated`: each enforces is_strict_owner() internally and returns
-- "Access denied" to non-owners, which is the intended design.

-- ============================================================================
-- 1. Pin search_path on the two immutability trigger functions
--    (they only RAISE EXCEPTION, so this is purely to satisfy the linter).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.prevent_disposition_update_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION 'Dispositions are immutable and cannot be updated or deleted.';
END;
$$;

CREATE OR REPLACE FUNCTION public.prevent_audit_log_update_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION 'Audit log entries are immutable.';
END;
$$;

-- ============================================================================
-- 2. Drop the dead 16-argument submit_call_dialog overload
--    (superseded by the 17-argument version in 20261019000001).
-- ============================================================================

DROP FUNCTION IF EXISTS public.submit_call_dialog(
    uuid, uuid, text, public.device_call_type, timestamptz, integer, text,
    integer, boolean, public.disposition_outcome, uuid[], text, text, integer,
    timestamptz, public.follow_up_type
);

-- ============================================================================
-- 3. Revoke API EXECUTE on trigger-only functions (they fire from triggers,
--    never as RPCs). Safe: trigger execution does not check EXECUTE.
-- ============================================================================

REVOKE EXECUTE ON FUNCTION public.prevent_disposition_update_delete() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.prevent_audit_log_update_delete()  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_new_user()                  FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.trg_enforce_profile_immutability() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.trg_sanitize_team_message()        FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.trg_team_messages_delete_guard()   FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.trg_team_messages_update_guard()   FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_call_recording_path()         FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- 4. Remove the last anon-callable SECURITY DEFINER functions.
--    These RLS/internal helpers must stay executable by `authenticated` (RLS
--    policies evaluate is_owner() / get_current_user_role() as the querying
--    role, and get_workday_timezone() backs the authenticated RPCs), but no
--    policy that applies to anonymous users calls them, so anon has no need.
--    After this, zero SECURITY DEFINER functions are callable by anon.
-- ============================================================================

REVOKE EXECUTE ON FUNCTION public.is_owner()                FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.get_current_user_role()   FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.get_workday_timezone()    FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.is_owner()                TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.get_current_user_role()   TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.get_workday_timezone()    TO authenticated, service_role;
