-- 20261212000001_caller_locations.sql
-- On-duty location check-ins.
--
-- Location is captured ONLY at two moments, and ONLY while the caller is on duty:
--   1. 'clock_in'   - when the caller starts a work shift
--   2. 'call_proof' - when the caller submits the post-call dialog for a call
-- There is no continuous or background tracking. Callers cannot write to the table
-- directly; they must use record_caller_location(), which validates every write.
-- Owners can read everything (and subscribe to live inserts via Supabase Realtime);
-- callers can read only their own rows.

-- ============================================================================
-- 0. Strict owner check
--    Trusts only the service role or a profile whose role is really 'owner'.
--    Location data deliberately does not rely on is_owner(): before
--    20261212000000_fix_is_owner.sql, is_owner() returned TRUE for every
--    signed-in user (`current_user` inside SECURITY DEFINER is always the
--    function owner). Keeping a separate check means location data stays
--    owner-only even on a database where that fix has not been applied yet.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.is_strict_owner()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
    SELECT (
        COALESCE(auth.role(), '') = 'service_role'
        OR COALESCE(current_setting('request.jwt.claim.role', true), '') = 'service_role'
        OR COALESCE((public.get_current_user_role() = 'owner'), false)
    );
$$;

REVOKE EXECUTE ON FUNCTION public.is_strict_owner() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_strict_owner() TO authenticated, service_role;

-- ============================================================================
-- 1. Table
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.caller_locations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    caller_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    session_id UUID REFERENCES public.caller_work_sessions(id) ON DELETE SET NULL,
    dial_attempt_id UUID REFERENCES public.dial_attempts(id) ON DELETE SET NULL,
    kind TEXT NOT NULL CHECK (kind IN ('clock_in', 'call_proof')),
    latitude DOUBLE PRECISION NOT NULL CHECK (latitude BETWEEN -90 AND 90),
    longitude DOUBLE PRECISION NOT NULL CHECK (longitude BETWEEN -180 AND 180),
    accuracy_m REAL CHECK (accuracy_m IS NULL OR accuracy_m >= 0),
    is_mocked BOOLEAN NOT NULL DEFAULT FALSE, -- device reported a mock/fake GPS provider
    captured_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Retries / offline replays must be idempotent: one clock_in point per session,
-- one call_proof point per dial attempt.
CREATE UNIQUE INDEX IF NOT EXISTS uq_caller_locations_clock_in
ON public.caller_locations (session_id)
WHERE kind = 'clock_in' AND session_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_caller_locations_call_proof
ON public.caller_locations (dial_attempt_id)
WHERE kind = 'call_proof' AND dial_attempt_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_caller_locations_caller_time
ON public.caller_locations (caller_id, captured_at DESC);

CREATE INDEX IF NOT EXISTS idx_caller_locations_time
ON public.caller_locations (captured_at DESC);

-- ============================================================================
-- 2. Row Level Security
-- ============================================================================

ALTER TABLE public.caller_locations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "caller_locations_owner_select" ON public.caller_locations;
CREATE POLICY "caller_locations_owner_select"
ON public.caller_locations FOR SELECT
TO authenticated
USING (public.is_strict_owner());

DROP POLICY IF EXISTS "caller_locations_self_select" ON public.caller_locations;
CREATE POLICY "caller_locations_self_select"
ON public.caller_locations FOR SELECT
TO authenticated
USING (caller_id = auth.uid());

-- No INSERT / UPDATE / DELETE policies: writes go through record_caller_location().
REVOKE INSERT, UPDATE, DELETE ON public.caller_locations FROM anon, authenticated;

-- ============================================================================
-- 3. Realtime (owner dashboard live view; RLS still applies to subscribers)
-- ============================================================================

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
       AND NOT EXISTS (
            SELECT 1 FROM pg_publication_tables
            WHERE pubname = 'supabase_realtime'
              AND schemaname = 'public'
              AND tablename = 'caller_locations'
       ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.caller_locations;
    END IF;
END $$;

-- ============================================================================
-- 4. RPC: record_caller_location
-- ============================================================================

CREATE OR REPLACE FUNCTION public.record_caller_location(
    p_kind TEXT,
    p_latitude DOUBLE PRECISION,
    p_longitude DOUBLE PRECISION,
    p_accuracy_m REAL DEFAULT NULL,
    p_dial_attempt_id UUID DEFAULT NULL,
    p_captured_at TIMESTAMPTZ DEFAULT NULL,
    p_is_mocked BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_session_id UUID;
    v_attempt RECORD;
    v_captured_at TIMESTAMPTZ;
    v_id UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF p_kind NOT IN ('clock_in', 'call_proof') THEN
        RAISE EXCEPTION 'Invalid location kind: %', p_kind;
    END IF;

    IF p_latitude IS NULL OR p_longitude IS NULL
       OR p_latitude NOT BETWEEN -90 AND 90
       OR p_longitude NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'Invalid coordinates.';
    END IF;

    -- Client clock may be skewed or the write may be an offline replay; accept a
    -- client timestamp only if it is not in the future and not older than 48h.
    v_captured_at := COALESCE(p_captured_at, now());
    IF v_captured_at > now() + interval '2 minutes'
       OR v_captured_at < now() - interval '48 hours' THEN
        v_captured_at := now();
    END IF;

    IF p_kind = 'clock_in' THEN
        -- Must be on duty: attach to the caller's active work session.
        SELECT id INTO v_session_id
        FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = TRUE
        ORDER BY started_at DESC
        LIMIT 1;

        IF v_session_id IS NULL THEN
            RAISE EXCEPTION 'NOT_CLOCKED_IN: Location can only be recorded during an active work shift.';
        END IF;

        INSERT INTO public.caller_locations
            (caller_id, session_id, kind, latitude, longitude, accuracy_m, is_mocked, captured_at)
        VALUES
            (v_caller_id, v_session_id, 'clock_in', p_latitude, p_longitude, p_accuracy_m, COALESCE(p_is_mocked, FALSE), v_captured_at)
        ON CONFLICT (session_id) WHERE kind = 'clock_in' AND session_id IS NOT NULL
        DO NOTHING
        RETURNING id INTO v_id;
    ELSE
        -- call_proof: must reference one of the caller's own dial attempts.
        IF p_dial_attempt_id IS NULL THEN
            RAISE EXCEPTION 'call_proof location requires a dial attempt id.';
        END IF;

        SELECT * INTO v_attempt
        FROM public.dial_attempts
        WHERE id = p_dial_attempt_id AND caller_id = v_caller_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Dial attempt not found or does not belong to you.';
        END IF;

        -- Link to the session that was active when the call was dialed (if any).
        SELECT id INTO v_session_id
        FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id
          AND started_at <= v_attempt.dialed_at
          AND (ended_at IS NULL OR ended_at >= v_attempt.dialed_at)
        ORDER BY started_at DESC
        LIMIT 1;

        INSERT INTO public.caller_locations
            (caller_id, session_id, dial_attempt_id, kind, latitude, longitude, accuracy_m, is_mocked, captured_at)
        VALUES
            (v_caller_id, v_session_id, p_dial_attempt_id, 'call_proof', p_latitude, p_longitude, p_accuracy_m, COALESCE(p_is_mocked, FALSE), v_captured_at)
        ON CONFLICT (dial_attempt_id) WHERE kind = 'call_proof' AND dial_attempt_id IS NOT NULL
        DO NOTHING
        RETURNING id INTO v_id;
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'recorded', v_id IS NOT NULL,
        'location_id', v_id
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.record_caller_location(TEXT, DOUBLE PRECISION, DOUBLE PRECISION, REAL, UUID, TIMESTAMPTZ, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_caller_location(TEXT, DOUBLE PRECISION, DOUBLE PRECISION, REAL, UUID, TIMESTAMPTZ, BOOLEAN) TO authenticated, service_role;

-- ============================================================================
-- 5. RPC: get_latest_caller_locations (owner only)
--    Latest point per caller + whether they are currently on duty.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_latest_caller_locations()
RETURNS TABLE (
    caller_id UUID,
    full_name TEXT,
    is_on_duty BOOLEAN,
    location_id UUID,
    kind TEXT,
    latitude DOUBLE PRECISION,
    longitude DOUBLE PRECISION,
    accuracy_m REAL,
    is_mocked BOOLEAN,
    captured_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
BEGIN
    IF NOT public.is_strict_owner() THEN
        RAISE EXCEPTION 'Access denied: owner only.';
    END IF;

    RETURN QUERY
    SELECT DISTINCT ON (l.caller_id)
        l.caller_id,
        p.full_name,
        EXISTS (
            SELECT 1 FROM public.caller_work_sessions s
            WHERE s.caller_id = l.caller_id AND s.is_active = TRUE
        ) AS is_on_duty,
        l.id,
        l.kind,
        l.latitude,
        l.longitude,
        l.accuracy_m,
        l.is_mocked,
        l.captured_at
    FROM public.caller_locations l
    JOIN public.profiles p ON p.id = l.caller_id
    ORDER BY l.caller_id, l.captured_at DESC;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_latest_caller_locations() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_latest_caller_locations() TO authenticated, service_role;

-- ============================================================================
-- 6. Retention (matches the 90-day policy in the employee agreement)
--    Schedule with pg_cron or a Supabase scheduled function, e.g.:
--      SELECT cron.schedule('purge-caller-locations', '0 3 * * *',
--                           $$SELECT public.purge_old_caller_locations()$$);
-- ============================================================================

CREATE OR REPLACE FUNCTION public.purge_old_caller_locations(p_days INT DEFAULT 90)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_deleted INT;
BEGIN
    DELETE FROM public.caller_locations
    WHERE captured_at < now() - make_interval(days => p_days);
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.purge_old_caller_locations(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_old_caller_locations(INT) TO service_role;
