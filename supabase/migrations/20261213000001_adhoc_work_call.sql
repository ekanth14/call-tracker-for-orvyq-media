-- Migration: 20261213000001_adhoc_work_call.sql
-- Description: "Log any work call while on duty".
--
-- Lets a clocked-in caller place a tracked work call to a number that is NOT in
-- their assigned lead list (a callback, a referral, a number given verbally).
-- The call is logged, verified and recorded exactly like a lead call, because
-- it reuses the existing dial_attempt -> submit_call_dialog -> recording flow.
--
-- Guard rails (identical to the consented on-duty model — this is NOT a way to
-- capture personal calls or to track off duty):
--   * The caller MUST be clocked in (an active caller_work_sessions row). A call
--     cannot be logged off duty.
--   * The existing Call Lock still applies (one open attempt at a time).
--   * An "ad-hoc" lead is created on the fly, assigned to that caller only, so
--     the NOT NULL calls.lead_id and all existing RLS/ownership rules hold.
--   * Only the single number the caller chose to dial through the app is
--     touched. The phone's own call log and personal calls are never ingested.

CREATE OR REPLACE FUNCTION public.start_adhoc_dial_attempt(
    p_number_e164 TEXT,
    p_device_id UUID DEFAULT NULL,
    p_name TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID;
    v_on_duty BOOLEAN;
    v_open_attempt_id UUID;
    v_lead_id UUID;
    v_lead_status public.lead_status;
    v_new_attempt_id UUID;
    v_name TEXT;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    -- Enforce the on-duty rule server-side: no active shift, no logging.
    SELECT EXISTS (
        SELECT 1 FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = true
    ) INTO v_on_duty;

    IF NOT v_on_duty THEN
        RAISE EXCEPTION 'NOT_ON_DUTY: Clock in before logging a work call.';
    END IF;

    -- Validate the number as E.164 (the client normalises before sending).
    IF p_number_e164 IS NULL OR p_number_e164 !~ '^\+[1-9][0-9]{7,14}$' THEN
        RAISE EXCEPTION 'INVALID_NUMBER: Enter a valid phone number.';
    END IF;

    -- Honour the existing Call Lock (one open attempt at a time).
    SELECT id INTO v_open_attempt_id
    FROM public.dial_attempts
    WHERE caller_id = v_caller_id AND status = 'open'
    LIMIT 1;

    IF v_open_attempt_id IS NOT NULL THEN
        RAISE EXCEPTION 'CALL_LOCKED: You have an open dial attempt (%) awaiting completion.', v_open_attempt_id;
    END IF;

    v_name := NULLIF(btrim(COALESCE(p_name, '')), '');

    -- Reuse this caller's own existing (ad-hoc or assigned) lead for the number
    -- if one exists, otherwise create an ad-hoc lead assigned to the caller.
    SELECT id, status INTO v_lead_id, v_lead_status
    FROM public.leads
    WHERE phone_e164 = p_number_e164 AND assigned_to = v_caller_id
    ORDER BY created_at DESC
    LIMIT 1;

    IF v_lead_id IS NULL THEN
        INSERT INTO public.leads (
            phone_e164, name, assigned_to, assigned_at, status, notes
        ) VALUES (
            p_number_e164,
            v_name,
            v_caller_id,
            timezone('utc'::text, now()),
            'in_progress',
            'Ad-hoc work call (dialed by caller, not from an imported list)'
        )
        RETURNING id INTO v_lead_id;
    ELSE
        IF v_lead_status = 'do_not_call' THEN
            RAISE EXCEPTION 'Lead is marked as Do Not Call.';
        END IF;
        UPDATE public.leads
        SET status = 'in_progress',
            name = COALESCE(name, v_name),
            updated_at = timezone('utc'::text, now())
        WHERE id = v_lead_id;
    END IF;

    INSERT INTO public.dial_attempts (
        lead_id, caller_id, device_id, dialed_at, status
    ) VALUES (
        v_lead_id, v_caller_id, p_device_id, timezone('utc'::text, now()), 'open'
    )
    RETURNING id INTO v_new_attempt_id;

    RETURN jsonb_build_object(
        'success', true,
        'dial_attempt_id', v_new_attempt_id,
        'lead_id', v_lead_id,
        'phone_e164', p_number_e164
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

-- Callable by signed-in callers only (anon cannot reach it).
REVOKE EXECUTE ON FUNCTION public.start_adhoc_dial_attempt(TEXT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_adhoc_dial_attempt(TEXT, UUID, TEXT) TO authenticated, service_role;
