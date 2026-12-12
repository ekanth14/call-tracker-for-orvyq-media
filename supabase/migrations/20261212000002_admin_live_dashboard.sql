-- 20261212000002_admin_live_dashboard.sql
-- Owner-only read models for the admin Live Dashboard (/live in the web portal):
--   1. get_live_team_overview()          one row per caller: duty state, today's
--                                         numbers, current call, last location
--   2. get_caller_live_details(caller)   everything about one caller as JSON
--
-- Both use public.is_strict_owner() (see 20261212000001_caller_locations.sql),
-- rather than public.is_owner(), so they stay owner-only even on a database
-- that has not yet applied 20261212000000_fix_is_owner.sql.
-- They only read data the platform already collects; nothing new is captured.

-- ============================================================================
-- Helpers: today's window in the workday timezone, and seconds worked in a window
-- ============================================================================

CREATE OR REPLACE FUNCTION public.work_seconds_between(
    p_caller_id UUID,
    p_from TIMESTAMPTZ,
    p_to TIMESTAMPTZ
)
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT COALESCE(SUM(GREATEST(0, EXTRACT(EPOCH FROM (
               LEAST(COALESCE(s.ended_at, now()), p_to) - GREATEST(s.started_at, p_from)
           )))), 0)::INTEGER
    FROM public.caller_work_sessions s
    WHERE s.caller_id = p_caller_id
      AND s.started_at < p_to
      AND COALESCE(s.ended_at, now()) > p_from;
$$;

-- Internal helper: not callable by API clients.
REVOKE EXECUTE ON FUNCTION public.work_seconds_between(UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.work_seconds_between(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO service_role;

-- ============================================================================
-- 1. Team overview
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_live_team_overview()
RETURNS TABLE (
    caller_id UUID,
    full_name TEXT,
    email TEXT,
    mobile_e164 TEXT,
    role TEXT,
    is_active BOOLEAN,
    status TEXT,                    -- 'on_call' | 'on_duty' | 'off_duty' | 'inactive'
    session_started_at TIMESTAMPTZ,
    active_seconds_today INTEGER,
    current_lead_name TEXT,
    current_dialed_at TIMESTAMPTZ,
    calls_today INTEGER,
    connected_today INTEGER,
    interested_today INTEGER,
    talk_seconds_today INTEGER,
    last_call_at TIMESTAMPTZ,
    open_flags INTEGER,
    location_kind TEXT,
    latitude DOUBLE PRECISION,
    longitude DOUBLE PRECISION,
    accuracy_m REAL,
    is_mocked BOOLEAN,
    location_captured_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_tz TEXT := public.get_workday_timezone();
    v_today DATE;
    v_day_start TIMESTAMPTZ;
    v_day_end TIMESTAMPTZ;
BEGIN
    IF NOT public.is_strict_owner() THEN
        RAISE EXCEPTION 'Access denied: owner only.';
    END IF;

    v_today := (now() AT TIME ZONE v_tz)::DATE;
    v_day_start := v_today::timestamp AT TIME ZONE v_tz;
    v_day_end := (v_today + 1)::timestamp AT TIME ZONE v_tz;

    RETURN QUERY
    SELECT
        p.id,
        p.full_name,
        p.email,
        p.mobile_e164,
        p.role::TEXT,
        p.is_active,
        CASE
            WHEN NOT p.is_active THEN 'inactive'
            WHEN ws.id IS NOT NULL AND da.id IS NOT NULL THEN 'on_call'
            WHEN ws.id IS NOT NULL THEN 'on_duty'
            ELSE 'off_duty'
        END,
        ws.started_at,
        public.work_seconds_between(p.id, v_day_start, v_day_end),
        CASE WHEN ws.id IS NOT NULL THEN COALESCE(ld.name, ld.company, ld.phone_e164) END,
        CASE WHEN ws.id IS NOT NULL THEN da.dialed_at END,
        COALESCE(ct.calls, 0),
        COALESCE(ct.connected, 0),
        COALESCE(ct.interested, 0),
        COALESCE(ct.talk_secs, 0),
        lc.last_call_at,
        COALESCE(fl.open_flags, 0),
        loc.kind,
        loc.latitude,
        loc.longitude,
        loc.accuracy_m,
        loc.is_mocked,
        loc.captured_at
    FROM public.profiles p
    LEFT JOIN LATERAL (
        SELECT s.id, s.started_at
        FROM public.caller_work_sessions s
        WHERE s.caller_id = p.id AND s.is_active = TRUE
        ORDER BY s.started_at DESC
        LIMIT 1
    ) ws ON TRUE
    LEFT JOIN LATERAL (
        SELECT a.id, a.lead_id, a.dialed_at
        FROM public.dial_attempts a
        WHERE a.caller_id = p.id AND a.status = 'open'
        ORDER BY a.dialed_at DESC
        LIMIT 1
    ) da ON TRUE
    LEFT JOIN public.leads ld ON ld.id = da.lead_id
    LEFT JOIN LATERAL (
        SELECT
            COUNT(*)::INTEGER AS calls,
            COUNT(*) FILTER (WHERE d.connected)::INTEGER AS connected,
            COUNT(*) FILTER (WHERE d.outcome = 'interested')::INTEGER AS interested,
            COALESCE(SUM(c.talk_secs), 0)::INTEGER AS talk_secs
        FROM public.calls c
        LEFT JOIN public.dispositions d ON d.call_id = c.id
        WHERE c.caller_id = p.id
          AND c.initiated_at >= v_day_start AND c.initiated_at < v_day_end
    ) ct ON TRUE
    LEFT JOIN LATERAL (
        SELECT MAX(c.initiated_at) AS last_call_at
        FROM public.calls c
        WHERE c.caller_id = p.id
    ) lc ON TRUE
    LEFT JOIN LATERAL (
        SELECT COUNT(*)::INTEGER AS open_flags
        FROM public.flags f
        WHERE f.caller_id = p.id AND f.status = 'open'
    ) fl ON TRUE
    LEFT JOIN LATERAL (
        SELECT l.kind, l.latitude, l.longitude, l.accuracy_m, l.is_mocked, l.captured_at
        FROM public.caller_locations l
        WHERE l.caller_id = p.id
        ORDER BY l.captured_at DESC
        LIMIT 1
    ) loc ON TRUE
    WHERE p.role <> 'owner'
    ORDER BY
        CASE
            WHEN NOT p.is_active THEN 3
            WHEN ws.id IS NOT NULL AND da.id IS NOT NULL THEN 0
            WHEN ws.id IS NOT NULL THEN 1
            ELSE 2
        END,
        p.full_name;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_live_team_overview() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_live_team_overview() TO authenticated, service_role;

-- ============================================================================
-- 2. Full details for one caller
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_caller_live_details(p_caller_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_tz TEXT := public.get_workday_timezone();
    v_today DATE;
    v_day_start TIMESTAMPTZ;
    v_day_end TIMESTAMPTZ;
    v_profile RECORD;
    v_session RECORD;
    v_result JSONB;
BEGIN
    IF NOT public.is_strict_owner() THEN
        RAISE EXCEPTION 'Access denied: owner only.';
    END IF;

    SELECT * INTO v_profile FROM public.profiles WHERE id = p_caller_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    v_today := (now() AT TIME ZONE v_tz)::DATE;
    v_day_start := v_today::timestamp AT TIME ZONE v_tz;
    v_day_end := (v_today + 1)::timestamp AT TIME ZONE v_tz;

    SELECT s.id, s.started_at INTO v_session
    FROM public.caller_work_sessions s
    WHERE s.caller_id = p_caller_id AND s.is_active = TRUE
    ORDER BY s.started_at DESC
    LIMIT 1;

    v_result := jsonb_build_object(
        'generated_at', now(),
        'timezone', v_tz,
        'workday', v_today,

        'profile', jsonb_build_object(
            'id', v_profile.id,
            'full_name', v_profile.full_name,
            'email', v_profile.email,
            'mobile_e164', v_profile.mobile_e164,
            'mobile_verified_at', v_profile.mobile_verified_at,
            'role', v_profile.role,
            'is_active', v_profile.is_active,
            'created_at', v_profile.created_at
        ),

        'duty', jsonb_build_object(
            'is_on_duty', v_session.id IS NOT NULL,
            'session_id', v_session.id,
            'session_started_at', v_session.started_at,
            'active_seconds_today', public.work_seconds_between(p_caller_id, v_day_start, v_day_end),
            'quota_target_seconds', 7200,
            'sessions_today', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'started_at', s.started_at,
                    'ended_at', s.ended_at,
                    'is_active', s.is_active,
                    'duration_seconds', CASE WHEN s.is_active
                        THEN GREATEST(0, EXTRACT(EPOCH FROM (now() - s.started_at)))::INTEGER
                        ELSE s.duration_seconds END
                ) ORDER BY s.started_at)
                FROM public.caller_work_sessions s
                WHERE s.caller_id = p_caller_id
                  AND s.started_at < v_day_end
                  AND COALESCE(s.ended_at, now()) > v_day_start
            ), '[]'::jsonb)
        ),

        'current_call', (
            SELECT jsonb_build_object(
                'dial_attempt_id', a.id,
                'dialed_at', a.dialed_at,
                'lead_id', l.id,
                'lead_name', l.name,
                'lead_company', l.company,
                'lead_phone', l.phone_e164
            )
            FROM public.dial_attempts a
            JOIN public.leads l ON l.id = a.lead_id
            WHERE a.caller_id = p_caller_id AND a.status = 'open'
            ORDER BY a.dialed_at DESC
            LIMIT 1
        ),

        'today', (
            SELECT jsonb_build_object(
                'calls', COUNT(*),
                'connected', COUNT(*) FILTER (WHERE d.connected),
                'interested', COUNT(*) FILTER (WHERE d.outcome = 'interested'),
                'not_interested', COUNT(*) FILTER (WHERE d.outcome = 'not_interested'),
                'not_connected', COUNT(*) FILTER (WHERE d.outcome = 'not_connected'),
                'talk_seconds', COALESCE(SUM(c.talk_secs), 0),
                'device_verified', COUNT(*) FILTER (WHERE c.source = 'device_log'),
                'manual', COUNT(*) FILTER (WHERE c.source <> 'device_log')
            )
            FROM public.calls c
            LEFT JOIN public.dispositions d ON d.call_id = c.id
            WHERE c.caller_id = p_caller_id
              AND c.initiated_at >= v_day_start AND c.initiated_at < v_day_end
        ),

        'last_7_days', (
            SELECT jsonb_agg(jsonb_build_object(
                'date', dd.day,
                'calls', COALESCE(agg.calls, 0),
                'connected', COALESCE(agg.connected, 0),
                'interested', COALESCE(agg.interested, 0),
                'talk_seconds', COALESCE(agg.talk_secs, 0),
                'work_seconds', public.work_seconds_between(p_caller_id, dd.day_start, dd.day_end)
            ) ORDER BY dd.day DESC)
            FROM (
                SELECT g::DATE AS day,
                       g::DATE::timestamp AT TIME ZONE v_tz AS day_start,
                       (g::DATE + 1)::timestamp AT TIME ZONE v_tz AS day_end
                FROM generate_series(v_today - 6, v_today, INTERVAL '1 day') g
            ) dd
            LEFT JOIN LATERAL (
                SELECT COUNT(*) AS calls,
                       COUNT(*) FILTER (WHERE d.connected) AS connected,
                       COUNT(*) FILTER (WHERE d.outcome = 'interested') AS interested,
                       SUM(c.talk_secs) AS talk_secs
                FROM public.calls c
                LEFT JOIN public.dispositions d ON d.call_id = c.id
                WHERE c.caller_id = p_caller_id
                  AND c.initiated_at >= dd.day_start AND c.initiated_at < dd.day_end
            ) agg ON TRUE
        ),

        'leads', jsonb_build_object(
            'assigned_total', (SELECT COUNT(*) FROM public.leads l WHERE l.assigned_to = p_caller_id),
            'by_status', COALESCE((
                SELECT jsonb_object_agg(x.status, x.n)
                FROM (
                    SELECT l.status::TEXT AS status, COUNT(*) AS n
                    FROM public.leads l
                    WHERE l.assigned_to = p_caller_id
                    GROUP BY l.status
                ) x
            ), '{}'::jsonb)
        ),

        'follow_ups', jsonb_build_object(
            'open', (SELECT COUNT(*) FROM public.follow_ups f
                     WHERE f.assigned_to = p_caller_id AND f.status = 'open'),
            'overdue', (SELECT COUNT(*) FROM public.follow_ups f
                        WHERE f.assigned_to = p_caller_id AND f.status = 'open' AND f.due_at < now()),
            'upcoming', COALESCE((
                SELECT jsonb_agg(u ORDER BY u.due_at)
                FROM (
                    SELECT f.id, f.due_at, f.type, l.name AS lead_name, l.company AS lead_company
                    FROM public.follow_ups f
                    JOIN public.leads l ON l.id = f.lead_id
                    WHERE f.assigned_to = p_caller_id AND f.status = 'open'
                    ORDER BY f.due_at
                    LIMIT 5
                ) u
            ), '[]'::jsonb)
        ),

        'recent_calls', COALESCE((
            SELECT jsonb_agg(rc ORDER BY rc.initiated_at DESC)
            FROM (
                SELECT
                    c.id,
                    c.initiated_at,
                    c.ended_at,
                    c.talk_secs,
                    c.source,
                    l.name AS lead_name,
                    l.company AS lead_company,
                    l.phone_e164 AS lead_phone,
                    d.outcome,
                    d.connected,
                    d.caller_claimed_connected,
                    d.note,
                    (SELECT array_agg(r.label ORDER BY r.sort_order)
                     FROM public.reasons r WHERE r.id = ANY(d.reason_ids)) AS reasons,
                    loc.latitude,
                    loc.longitude,
                    loc.accuracy_m,
                    loc.is_mocked
                FROM public.calls c
                LEFT JOIN public.leads l ON l.id = c.lead_id
                LEFT JOIN public.dispositions d ON d.call_id = c.id
                LEFT JOIN LATERAL (
                    -- submit_call_dialog stores calls.initiated_at = dial_attempts.dialed_at
                    SELECT cl.latitude, cl.longitude, cl.accuracy_m, cl.is_mocked
                    FROM public.dial_attempts a
                    JOIN public.caller_locations cl
                      ON cl.dial_attempt_id = a.id AND cl.kind = 'call_proof'
                    WHERE a.caller_id = c.caller_id
                      AND a.lead_id = c.lead_id
                      AND a.dialed_at = c.initiated_at
                    LIMIT 1
                ) loc ON TRUE
                WHERE c.caller_id = p_caller_id
                ORDER BY c.initiated_at DESC
                LIMIT 25
            ) rc
        ), '[]'::jsonb),

        'locations_today', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', l.id,
                'kind', l.kind,
                'latitude', l.latitude,
                'longitude', l.longitude,
                'accuracy_m', l.accuracy_m,
                'is_mocked', l.is_mocked,
                'captured_at', l.captured_at
            ) ORDER BY l.captured_at)
            FROM public.caller_locations l
            WHERE l.caller_id = p_caller_id
              AND l.captured_at >= v_day_start AND l.captured_at < v_day_end
        ), '[]'::jsonb),

        'last_location', (
            SELECT jsonb_build_object(
                'kind', l.kind,
                'latitude', l.latitude,
                'longitude', l.longitude,
                'accuracy_m', l.accuracy_m,
                'is_mocked', l.is_mocked,
                'captured_at', l.captured_at
            )
            FROM public.caller_locations l
            WHERE l.caller_id = p_caller_id
            ORDER BY l.captured_at DESC
            LIMIT 1
        ),

        'flags', jsonb_build_object(
            'open', (SELECT COUNT(*) FROM public.flags f
                     WHERE f.caller_id = p_caller_id AND f.status = 'open'),
            'recent', COALESCE((
                SELECT jsonb_agg(fr ORDER BY fr.created_at DESC)
                FROM (
                    SELECT f.id, f.rule_code, f.severity, f.status, f.created_at
                    FROM public.flags f
                    WHERE f.caller_id = p_caller_id
                    ORDER BY f.created_at DESC
                    LIMIT 5
                ) fr
            ), '[]'::jsonb)
        ),

        'devices', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', dv.id,
                'device_label', dv.device_label,
                'app_version', dv.app_version,
                'last_sync_at', dv.last_sync_at,
                'permissions_ok', dv.permissions_ok
            ) ORDER BY dv.last_sync_at DESC NULLS LAST)
            FROM public.devices dv
            WHERE dv.profile_id = p_caller_id
        ), '[]'::jsonb)
    );

    RETURN v_result;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_caller_live_details(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_caller_live_details(UUID) TO authenticated, service_role;
