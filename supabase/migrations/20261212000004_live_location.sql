-- 20261212000004_live_location.sql
-- Continuous on-duty location sharing.
--
-- Adds a third location kind, 'live': a stream of GPS points sent by the Zion
-- Call Tracker app while the employee is clocked in, so owners can watch the
-- team move in real time on the Live Dashboard. Same rules as the other kinds:
--   * only while on duty (an active work session is required);
--   * written only through record_caller_location() (no direct table writes);
--   * owners and the employee themselves can read, nobody else.
-- When the employee clocks out, the app stops the stream, so there is no
-- off-duty or background-while-off-duty tracking.
--
-- Unlike 'clock_in' and 'call_proof' there is no idempotency key: many points
-- are expected per shift. To bound row growth and ignore a misbehaving client,
-- the function keeps at most one 'live' point per ~15 seconds per session.

-- 1. Allow the new kind.
ALTER TABLE public.caller_locations DROP CONSTRAINT IF EXISTS caller_locations_kind_check;
ALTER TABLE public.caller_locations
    ADD CONSTRAINT caller_locations_kind_check
    CHECK (kind IN ('clock_in', 'call_proof', 'live'));

-- Helps the per-session throttle check and shift trail queries.
CREATE INDEX IF NOT EXISTS idx_caller_locations_session_live
ON public.caller_locations (session_id, captured_at DESC)
WHERE kind = 'live';

-- 2. Teach record_caller_location about 'live'.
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

    IF p_kind NOT IN ('clock_in', 'call_proof', 'live') THEN
        RAISE EXCEPTION 'Invalid location kind: %', p_kind;
    END IF;

    IF p_latitude IS NULL OR p_longitude IS NULL
       OR p_latitude NOT BETWEEN -90 AND 90
       OR p_longitude NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'Invalid coordinates.';
    END IF;

    v_captured_at := COALESCE(p_captured_at, now());
    IF v_captured_at > now() + interval '2 minutes'
       OR v_captured_at < now() - interval '48 hours' THEN
        v_captured_at := now();
    END IF;

    IF p_kind IN ('clock_in', 'live') THEN
        -- Must be on duty: attach to the caller's active work session.
        SELECT id INTO v_session_id
        FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = TRUE
        ORDER BY started_at DESC
        LIMIT 1;

        IF v_session_id IS NULL THEN
            RAISE EXCEPTION 'NOT_CLOCKED_IN: Location can only be recorded during an active work shift.';
        END IF;

        IF p_kind = 'clock_in' THEN
            INSERT INTO public.caller_locations
                (caller_id, session_id, kind, latitude, longitude, accuracy_m, is_mocked, captured_at)
            VALUES
                (v_caller_id, v_session_id, 'clock_in', p_latitude, p_longitude, p_accuracy_m, COALESCE(p_is_mocked, FALSE), v_captured_at)
            ON CONFLICT (session_id) WHERE kind = 'clock_in' AND session_id IS NOT NULL
            DO NOTHING
            RETURNING id INTO v_id;
        ELSE
            -- live: keep at most one point per ~15s per session.
            IF EXISTS (
                SELECT 1 FROM public.caller_locations
                WHERE session_id = v_session_id
                  AND kind = 'live'
                  AND captured_at > now() - interval '15 seconds'
            ) THEN
                RETURN jsonb_build_object('success', true, 'recorded', false, 'throttled', true);
            END IF;

            INSERT INTO public.caller_locations
                (caller_id, session_id, kind, latitude, longitude, accuracy_m, is_mocked, captured_at)
            VALUES
                (v_caller_id, v_session_id, 'live', p_latitude, p_longitude, p_accuracy_m, COALESCE(p_is_mocked, FALSE), v_captured_at)
            RETURNING id INTO v_id;
        END IF;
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
