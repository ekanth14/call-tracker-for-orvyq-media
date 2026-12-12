-- supabase/tests/is_owner_regression.sql
-- Regression test for 20261212000000_fix_is_owner.sql.
--
-- Run against any Supabase database (local `supabase start` or a branch) as an
-- administrator, e.g.:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/is_owner_regression.sql
--
-- Everything runs inside one transaction that is rolled back: no data is kept.
-- API requests are simulated the way PostgREST makes them (SET ROLE plus
-- request.jwt.claims). Any failed check raises an error and stops the script.

\set ON_ERROR_STOP on
BEGIN;

-- Test users (handle_new_user creates their profiles)
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
    ('7e570000-0000-4000-8000-0000000000a1', 'is-owner-test-owner@example.invalid', '{"full_name":"Test Owner"}'),
    ('7e570000-0000-4000-8000-0000000000b1', 'is-owner-test-c1@example.invalid',    '{"full_name":"Test Caller One"}'),
    ('7e570000-0000-4000-8000-0000000000b2', 'is-owner-test-c2@example.invalid',    '{"full_name":"Test Caller Two"}');
UPDATE public.profiles SET role = 'owner' WHERE id = '7e570000-0000-4000-8000-0000000000a1';
INSERT INTO public.caller_work_sessions (caller_id, started_at, is_active)
VALUES ('7e570000-0000-4000-8000-0000000000b2', now() - interval '10 minutes', TRUE);

-- ---------------------------------------------------------------------------
-- 1. Direct administrator session (this connection, no JWT): owner rights
-- ---------------------------------------------------------------------------
DO $$ BEGIN
    ASSERT public.is_owner(), 'direct admin session should be owner';
END $$;

-- ---------------------------------------------------------------------------
-- 2. Caller One through the API: no owner rights, sees only own data
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
    '{"sub":"7e570000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);

DO $$
DECLARE
    v_n INT;
BEGIN
    ASSERT NOT public.is_owner(), 'caller must not be owner';

    SELECT count(*) INTO v_n FROM public.profiles
    WHERE id::text LIKE '7e570000-%';
    ASSERT v_n = 1, format('caller should see only their own profile, saw %s', v_n);

    SELECT count(*) INTO v_n FROM public.caller_work_sessions
    WHERE caller_id = '7e570000-0000-4000-8000-0000000000b2';
    ASSERT v_n = 0, 'caller must not see another caller''s work sessions';

    -- Privilege escalation: promote self to owner
    BEGIN
        UPDATE public.profiles SET role = 'owner'
        WHERE id = '7e570000-0000-4000-8000-0000000000b1';
        RAISE EXCEPTION 'ESCALATION: caller was able to change their own role';
    EXCEPTION
        WHEN raise_exception THEN
            IF SQLERRM LIKE 'ESCALATION%' THEN RAISE; END IF;  -- the update succeeded
            -- otherwise trg_enforce_profile_immutability refused it: expected
    END;

    -- Reactivating / deactivating accounts is owner-only too
    BEGIN
        UPDATE public.profiles SET is_active = FALSE
        WHERE id = '7e570000-0000-4000-8000-0000000000b1';
        RAISE EXCEPTION 'ESCALATION: caller was able to change is_active';
    EXCEPTION
        WHEN raise_exception THEN
            IF SQLERRM LIKE 'ESCALATION%' THEN RAISE; END IF;
    END;

    -- Another caller's quota is owner-only
    BEGIN
        PERFORM public.get_daily_caller_quota('7e570000-0000-4000-8000-0000000000b2'::uuid, NULL::date);
        RAISE EXCEPTION 'ESCALATION: caller read another caller''s quota';
    EXCEPTION
        WHEN raise_exception THEN
            IF SQLERRM LIKE 'ESCALATION%' THEN RAISE; END IF;
    END;

    -- Callers can still edit their own non-protected fields
    UPDATE public.profiles SET full_name = 'Test Caller One (renamed)'
    WHERE id = '7e570000-0000-4000-8000-0000000000b1';
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ASSERT v_n = 1, 'caller should still be able to rename themselves';
END $$;

-- ---------------------------------------------------------------------------
-- 3. Owner through the API: owner rights, sees everyone
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
    '{"sub":"7e570000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);

DO $$
DECLARE
    v_n INT;
BEGIN
    ASSERT public.is_owner(), 'owner should be owner';
    SELECT count(*) INTO v_n FROM public.profiles WHERE id::text LIKE '7e570000-%';
    ASSERT v_n = 3, format('owner should see all 3 test profiles, saw %s', v_n);
    SELECT count(*) INTO v_n FROM public.caller_work_sessions
    WHERE caller_id = '7e570000-0000-4000-8000-0000000000b2';
    ASSERT v_n = 1, 'owner should see caller work sessions';
END $$;

-- ---------------------------------------------------------------------------
-- 4. Service-role API request: owner rights
-- ---------------------------------------------------------------------------
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

DO $$ BEGIN
    ASSERT public.is_owner(), 'service role should be owner';
END $$;

-- ---------------------------------------------------------------------------
-- 5. Anonymous API request: no owner rights
-- ---------------------------------------------------------------------------
RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);

DO $$ BEGIN
    ASSERT NOT public.is_owner(), 'anon must not be owner';
END $$;

RESET ROLE;
\echo 'is_owner regression: all checks passed'
ROLLBACK;
