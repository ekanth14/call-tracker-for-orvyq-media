-- ============================================================================
-- Recent team activity feed for the admin Live Dashboard
-- ----------------------------------------------------------------------------
-- A single owner-only RPC that merges the team's recent events into one
-- reverse-chronological list the dashboard can poll and refresh over Realtime:
--
--   * deal       - a call a caller marked "interested" (the high-value event an
--                  owner most wants to be alerted to, e.g. a closed deal)
--   * call       - any other completed call, with its outcome
--   * recording  - a call recording became available to listen to
--   * clock_in   - a caller started a shift
--   * clock_out  - a caller ended a shift
--
-- Each call/deal/recording event carries the matching call recording (if any)
-- so the dashboard can play it inline. Access is gated by is_strict_owner(),
-- the same strict check the location and dashboard RPCs use, so a caller can
-- never read the whole team's activity.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_recent_activity(
    p_limit INT DEFAULT 60,
    p_since TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_limit INT := LEAST(GREATEST(COALESCE(p_limit, 60), 1), 200);
    v_since TIMESTAMPTZ := COALESCE(p_since, now() - INTERVAL '24 hours');
    v_result JSONB;
BEGIN
    IF NOT public.is_strict_owner() THEN
        RAISE EXCEPTION 'Only owners can view team activity';
    END IF;

    WITH events AS (
        -- Completed calls (those with a saved disposition). Interested => deal.
        SELECT
            ('call:' || c.id::text)                     AS event_id,
            d.submitted_at                              AS at,
            CASE WHEN d.outcome = 'interested'
                 THEN 'deal' ELSE 'call' END            AS type,
            c.caller_id                                 AS caller_id,
            c.id                                        AS call_id,
            l.name                                      AS lead_name,
            l.company                                   AS lead_company,
            l.phone_e164                                AS lead_phone,
            d.outcome::text                             AS outcome,
            c.talk_secs                                 AS talk_secs,
            d.connected                                 AS connected,
            d.note                                      AS note
        FROM public.calls c
        JOIN public.dispositions d ON d.call_id = c.id
        LEFT JOIN public.leads l ON l.id = c.lead_id
        WHERE d.submitted_at >= v_since

        UNION ALL
        -- A dialer recording was uploaded and attached.
        SELECT
            ('rec:' || r.id::text),
            r.created_at,
            'recording',
            r.caller_id,
            r.call_id,
            l.name, l.company, l.phone_e164,
            NULL::text,
            r.duration_seconds,
            NULL::boolean,
            NULL::text
        FROM public.call_recordings r
        LEFT JOIN public.leads l ON l.id = r.lead_id
        WHERE r.created_at >= v_since

        UNION ALL
        -- Shift started.
        SELECT
            ('clockin:' || s.id::text),
            s.started_at,
            'clock_in',
            s.caller_id,
            NULL::uuid,
            NULL::text, NULL::text, NULL::text,
            NULL::text,
            NULL::int,
            NULL::boolean,
            NULL::text
        FROM public.caller_work_sessions s
        WHERE s.started_at >= v_since

        UNION ALL
        -- Shift ended.
        SELECT
            ('clockout:' || s.id::text),
            s.ended_at,
            'clock_out',
            s.caller_id,
            NULL::uuid,
            NULL::text, NULL::text, NULL::text,
            NULL::text,
            s.duration_seconds,
            NULL::boolean,
            NULL::text
        FROM public.caller_work_sessions s
        WHERE s.ended_at IS NOT NULL AND s.ended_at >= v_since
    ),
    ranked AS (
        SELECT
            e.*,
            p.full_name   AS caller_name,
            p.mobile_e164 AS caller_phone
        FROM events e
        JOIN public.profiles p ON p.id = e.caller_id
        ORDER BY e.at DESC
        LIMIT v_limit
    )
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'event_id',     r.event_id,
                'at',           r.at,
                'type',         r.type,
                'caller_id',    r.caller_id,
                'caller_name',  r.caller_name,
                'caller_phone', r.caller_phone,
                'lead_name',    r.lead_name,
                'lead_company', r.lead_company,
                'lead_phone',   r.lead_phone,
                'outcome',      r.outcome,
                'talk_secs',    r.talk_secs,
                'connected',    r.connected,
                'note',         r.note,
                'call_id',      r.call_id,
                'recording',    rec.recording
            )
            ORDER BY r.at DESC
        ),
        '[]'::jsonb
    )
    INTO v_result
    FROM ranked r
    LEFT JOIN LATERAL (
        SELECT to_jsonb(cr_row) AS recording
        FROM (
            SELECT cr.id, cr.call_id, cr.duration_seconds, cr.mime_type,
                   cr.size_bytes, cr.match_method, cr.created_at
            FROM public.call_recordings cr
            WHERE r.call_id IS NOT NULL AND cr.call_id = r.call_id
            LIMIT 1
        ) cr_row
    ) rec ON TRUE;

    RETURN v_result;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_recent_activity(INT, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_recent_activity(INT, TIMESTAMPTZ) TO authenticated, service_role;
