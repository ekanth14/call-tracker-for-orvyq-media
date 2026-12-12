-- 20261212000003_call_recordings.sql
-- Call recordings for owner review.
--
-- How recordings get here: Android blocks third-party apps from recording phone
-- calls, so the caller app does NOT record anything itself. The phone's own
-- dialer records the call (automatic call recording, a setting on Samsung,
-- Xiaomi, Oppo, Realme, Vivo, OnePlus and other dialers). After the caller
-- submits the post-call dialog, the app finds that dialer recording for THAT
-- lead's call only (matched by number, time and duration), uploads it to the
-- private 'call-recordings' bucket and attaches it with attach_call_recording().
--
-- Who can listen: owners only. The web portal signs a short-lived URL on the
-- server after checking the owner role, and every play is written to
-- call_recording_access_log. Callers can see and play only their own calls'
-- recordings, never anyone else's.
--
-- Owners can switch the feature off with set_call_recording_settings(); the app
-- then stops uploading and this function refuses new recordings.
-- Retention: scripts/purge-call-recordings.ts deletes audio older than
-- settings.call_recording.retention_days (default 90).

-- ============================================================================
-- 1. Setting: on/off switch and retention
-- ============================================================================

INSERT INTO public.settings (key, value, description)
VALUES (
    'call_recording',
    '{"enabled": true, "retention_days": 90}'::jsonb,
    'Upload the phone''s own call recordings for lead calls made through the app, and how many days to keep them'
)
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.is_call_recording_enabled()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT COALESCE(
        (SELECT (value ->> 'enabled')::boolean FROM public.settings WHERE key = 'call_recording'),
        false
    );
$$;

REVOKE EXECUTE ON FUNCTION public.is_call_recording_enabled() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_call_recording_enabled() TO authenticated, service_role;

-- Owner-only switch (uses is_strict_owner from 20261212000001).
CREATE OR REPLACE FUNCTION public.set_call_recording_settings(
    p_enabled BOOLEAN,
    p_retention_days INT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_current JSONB;
    v_retention INT;
BEGIN
    IF NOT public.is_strict_owner() THEN
        RAISE EXCEPTION 'Access denied: owner only.';
    END IF;
    IF p_enabled IS NULL THEN
        RAISE EXCEPTION 'p_enabled is required.';
    END IF;

    SELECT value INTO v_current FROM public.settings WHERE key = 'call_recording';
    v_retention := COALESCE(p_retention_days, (v_current ->> 'retention_days')::int, 90);
    IF v_retention < 1 OR v_retention > 3650 THEN
        RAISE EXCEPTION 'Retention must be between 1 and 3650 days.';
    END IF;

    INSERT INTO public.settings (key, value, description, updated_at)
    VALUES (
        'call_recording',
        jsonb_build_object('enabled', p_enabled, 'retention_days', v_retention),
        'Upload the phone''s own call recordings for lead calls made through the app, and how many days to keep them',
        timezone('utc'::text, now())
    )
    ON CONFLICT (key) DO UPDATE
        SET value = EXCLUDED.value,
            updated_at = EXCLUDED.updated_at;

    RETURN jsonb_build_object('enabled', p_enabled, 'retention_days', v_retention);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_call_recording_settings(BOOLEAN, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_call_recording_settings(BOOLEAN, INT) TO authenticated, service_role;

-- ============================================================================
-- 2. Recordings table
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.call_recordings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    call_id UUID NOT NULL UNIQUE REFERENCES public.calls(id) ON DELETE CASCADE,
    dial_attempt_id UUID UNIQUE REFERENCES public.dial_attempts(id) ON DELETE SET NULL,
    caller_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    lead_id UUID REFERENCES public.leads(id) ON DELETE SET NULL,
    storage_path TEXT NOT NULL UNIQUE,
    mime_type TEXT NOT NULL,
    size_bytes BIGINT NOT NULL CHECK (size_bytes > 0),
    duration_seconds INT CHECK (duration_seconds IS NULL OR duration_seconds BETWEEN 0 AND 14400),
    recorded_at TIMESTAMPTZ,
    -- How the app matched the dialer file to the call: 'number_in_name' (the lead's
    -- number is in the file name) or 'time_and_duration' (timing and length only)
    match_method TEXT NOT NULL CHECK (match_method IN ('number_in_name', 'time_and_duration')),
    -- Folder and file name on the phone, e.g. 'Recordings/Call/' + '...m4a' (diagnostics)
    source_path TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE INDEX IF NOT EXISTS idx_call_recordings_caller_created
    ON public.call_recordings (caller_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_call_recordings_created
    ON public.call_recordings (created_at);

ALTER TABLE public.call_recordings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Owners can view call recordings" ON public.call_recordings;
CREATE POLICY "Owners can view call recordings"
    ON public.call_recordings FOR SELECT
    TO authenticated
    USING (public.is_strict_owner());

DROP POLICY IF EXISTS "Callers can view their own call recordings" ON public.call_recordings;
CREATE POLICY "Callers can view their own call recordings"
    ON public.call_recordings FOR SELECT
    TO authenticated
    USING (caller_id = auth.uid());

-- No direct writes: rows come only from attach_call_recording() (or the service role).
REVOKE INSERT, UPDATE, DELETE ON public.call_recordings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.call_recordings TO authenticated;
GRANT ALL ON public.call_recordings TO service_role;

-- Keep the legacy calls.recording_path column in step for older reports.
CREATE OR REPLACE FUNCTION public.sync_call_recording_path()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        UPDATE public.calls SET recording_path = NULL
         WHERE id = OLD.call_id AND recording_path = OLD.storage_path;
        RETURN OLD;
    END IF;
    UPDATE public.calls SET recording_path = NEW.storage_path WHERE id = NEW.call_id;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_call_recording_path ON public.call_recordings;
CREATE TRIGGER trg_sync_call_recording_path
    AFTER INSERT OR DELETE ON public.call_recordings
    FOR EACH ROW EXECUTE FUNCTION public.sync_call_recording_path();

-- ============================================================================
-- 3. Who listened, and when
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.call_recording_access_log (
    id BIGSERIAL PRIMARY KEY,
    recording_id UUID REFERENCES public.call_recordings(id) ON DELETE SET NULL,
    call_id UUID,
    accessed_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    accessed_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE INDEX IF NOT EXISTS idx_call_recording_access_recording
    ON public.call_recording_access_log (recording_id, accessed_at DESC);

ALTER TABLE public.call_recording_access_log ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Owners can view recording access log" ON public.call_recording_access_log;
CREATE POLICY "Owners can view recording access log"
    ON public.call_recording_access_log FOR SELECT
    TO authenticated
    USING (public.is_strict_owner());

-- Written by the web portal's server route with the service role only.
REVOKE INSERT, UPDATE, DELETE ON public.call_recording_access_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.call_recording_access_log TO authenticated;
GRANT ALL ON public.call_recording_access_log TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.call_recording_access_log_id_seq TO service_role;

-- ============================================================================
-- 4. Private storage bucket: callers may only add files to their own folder
--    ('<caller uuid>/<dial attempt uuid>.<ext>') and read back their own files.
--    Nobody but the service role can overwrite or delete, or read other callers'
--    files; owners listen through short-lived signed URLs made by the server.
-- ============================================================================

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('call-recordings', 'call-recordings', false, 52428800, ARRAY['audio/*'])
ON CONFLICT (id) DO UPDATE
    SET public = false,
        file_size_limit = EXCLUDED.file_size_limit,
        allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Callers upload their own call recordings" ON storage.objects;
CREATE POLICY "Callers upload their own call recordings"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (
        bucket_id = 'call-recordings'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND public.is_call_recording_enabled()
    );

-- A caller may read back only files in their own folder (needed by the storage
-- API for upload retries, and lets an employee hear their own calls).
DROP POLICY IF EXISTS "Callers read their own call recordings" ON storage.objects;
CREATE POLICY "Callers read their own call recordings"
    ON storage.objects FOR SELECT
    TO authenticated
    USING (
        bucket_id = 'call-recordings'
        AND (storage.foldername(name))[1] = auth.uid()::text
    );

-- ============================================================================
-- 5. attach_call_recording(): link an uploaded file to the caller's own call
-- ============================================================================

CREATE OR REPLACE FUNCTION public.attach_call_recording(
    p_dial_attempt_id UUID,
    p_storage_path TEXT,
    p_mime_type TEXT,
    p_size_bytes BIGINT,
    p_duration_seconds INT,
    p_recorded_at TIMESTAMPTZ,
    p_match_method TEXT,
    p_source_path TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, storage, pg_temp
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_attempt RECORD;
    v_call_id UUID;
    v_object RECORD;
    v_size BIGINT;
    v_mime TEXT;
    v_id UUID;
    v_existing UUID;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF NOT public.is_call_recording_enabled() THEN
        RAISE EXCEPTION 'RECORDING_DISABLED: Call recording is switched off.';
    END IF;

    SELECT * INTO v_attempt FROM public.dial_attempts WHERE id = p_dial_attempt_id;
    IF NOT FOUND OR v_attempt.caller_id <> v_caller_id THEN
        RAISE EXCEPTION 'Dial attempt not found.';
    END IF;

    -- The post-call dialog must already be submitted (same lookup as submit_call_dialog).
    SELECT id INTO v_call_id
      FROM public.calls
     WHERE lead_id = v_attempt.lead_id
       AND caller_id = v_caller_id
       AND initiated_at = v_attempt.dialed_at
     ORDER BY created_at
     LIMIT 1;
    IF v_call_id IS NULL THEN
        RAISE EXCEPTION 'CALL_NOT_SUBMITTED: Submit the post-call dialog first.';
    END IF;

    -- Already attached? Idempotent for retries.
    SELECT id INTO v_existing FROM public.call_recordings WHERE call_id = v_call_id;
    IF v_existing IS NOT NULL THEN
        RETURN jsonb_build_object('success', true, 'duplicate', true,
                                  'recording_id', v_existing, 'call_id', v_call_id);
    END IF;

    -- The file must sit in the caller's own folder and be named after this attempt.
    IF p_storage_path IS NULL
       OR p_storage_path !~ ('^' || v_caller_id::text || '/' || p_dial_attempt_id::text || '\.[a-z0-9]{1,5}$') THEN
        RAISE EXCEPTION 'Invalid storage path.';
    END IF;

    SELECT * INTO v_object
      FROM storage.objects
     WHERE bucket_id = 'call-recordings' AND name = p_storage_path;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Recording file not found in storage.';
    END IF;

    IF p_match_method IS NULL OR p_match_method NOT IN ('number_in_name', 'time_and_duration') THEN
        RAISE EXCEPTION 'Invalid match method.';
    END IF;

    -- Trust the stored object's size and type over what the client says.
    v_size := COALESCE(NULLIF(v_object.metadata ->> 'size', '')::bigint, p_size_bytes);
    v_mime := COALESCE(NULLIF(v_object.metadata ->> 'mimetype', ''), p_mime_type, 'audio/mpeg');
    IF v_size IS NULL OR v_size <= 0 THEN
        RAISE EXCEPTION 'Recording file is empty.';
    END IF;
    IF v_mime NOT LIKE 'audio/%' THEN
        RAISE EXCEPTION 'Recording must be an audio file.';
    END IF;

    INSERT INTO public.call_recordings (
        call_id, dial_attempt_id, caller_id, lead_id, storage_path, mime_type,
        size_bytes, duration_seconds, recorded_at, match_method, source_path
    ) VALUES (
        v_call_id, p_dial_attempt_id, v_caller_id, v_attempt.lead_id, p_storage_path, v_mime,
        v_size,
        CASE WHEN p_duration_seconds BETWEEN 0 AND 14400 THEN p_duration_seconds END,
        CASE WHEN p_recorded_at BETWEEN now() - interval '7 days' AND now() + interval '5 minutes'
             THEN p_recorded_at END,
        p_match_method,
        left(p_source_path, 300)
    )
    ON CONFLICT (call_id) DO NOTHING
    RETURNING id INTO v_id;

    IF v_id IS NULL THEN
        SELECT id INTO v_id FROM public.call_recordings WHERE call_id = v_call_id;
        RETURN jsonb_build_object('success', true, 'duplicate', true,
                                  'recording_id', v_id, 'call_id', v_call_id);
    END IF;

    RETURN jsonb_build_object('success', true, 'duplicate', false,
                              'recording_id', v_id, 'call_id', v_call_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.attach_call_recording(UUID, TEXT, TEXT, BIGINT, INT, TIMESTAMPTZ, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.attach_call_recording(UUID, TEXT, TEXT, BIGINT, INT, TIMESTAMPTZ, TEXT, TEXT) TO authenticated, service_role;
