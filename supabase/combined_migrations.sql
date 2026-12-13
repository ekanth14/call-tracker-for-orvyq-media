-- ============================================================================
-- ZION CALL TRACKER: COMBINED MIGRATIONS (PHASE 0 & PHASE 1)
-- Run this in Supabase Dashboard SQL Editor or via `supabase db push`
-- ============================================================================

-- ============================================================================
-- PART 1: INITIAL SCHEMA (20261017000001_initial_schema.sql)
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- Enums
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'user_role') THEN
        CREATE TYPE user_role AS ENUM ('owner', 'manager', 'caller');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'lead_status') THEN
        CREATE TYPE lead_status AS ENUM ('new', 'assigned', 'in_progress', 'called', 'interested', 'not_interested', 'follow_up', 'unreachable', 'do_not_call');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'dnd_status') THEN
        CREATE TYPE dnd_status AS ENUM ('unknown', 'clear', 'registered');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'call_source') THEN
        CREATE TYPE call_source AS ENUM ('device_log', 'provider');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'call_status') THEN
        CREATE TYPE call_status AS ENUM (
            'initiated',
            'caller_ringing',
            'caller_no_answer',
            'client_ringing',
            'connected',
            'client_no_answer',
            'client_busy',
            'failed',
            'completed',
            'awaiting_disposition',
            'closed'
        );
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'dial_attempt_status') THEN
        CREATE TYPE dial_attempt_status AS ENUM ('open', 'matched', 'no_call_detected', 'closed');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'device_call_type') THEN
        CREATE TYPE device_call_type AS ENUM ('outgoing', 'incoming', 'missed');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'disposition_outcome') THEN
        CREATE TYPE disposition_outcome AS ENUM ('interested', 'not_interested', 'not_connected');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'follow_up_type') THEN
        CREATE TYPE follow_up_type AS ENUM ('callback', 'proposal', 'demo', 'meeting');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'follow_up_status') THEN
        CREATE TYPE follow_up_status AS ENUM ('open', 'done', 'cancelled');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'flag_severity') THEN
        CREATE TYPE flag_severity AS ENUM ('info', 'warn', 'high');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'flag_status') THEN
        CREATE TYPE flag_status AS ENUM ('open', 'dismissed', 'confirmed');
    END IF;
END $$;

-- Profiles table (linked to auth.users)
CREATE TABLE IF NOT EXISTS profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name TEXT NOT NULL,
    role user_role NOT NULL DEFAULT 'caller',
    email TEXT,
    mobile_e164 TEXT UNIQUE,
    mobile_verified_at TIMESTAMPTZ,
    is_active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Lead Batches
CREATE TABLE IF NOT EXISTS lead_batches (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    source TEXT,
    created_by UUID REFERENCES profiles(id) ON DELETE SET NULL,
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Leads
CREATE TABLE IF NOT EXISTS leads (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    batch_id UUID REFERENCES lead_batches(id) ON DELETE SET NULL,
    phone_e164 TEXT NOT NULL UNIQUE,
    name TEXT,
    company TEXT,
    notes TEXT,
    assigned_to UUID REFERENCES profiles(id) ON DELETE SET NULL,
    assigned_at TIMESTAMPTZ,
    status lead_status NOT NULL DEFAULT 'new',
    dnd_status dnd_status NOT NULL DEFAULT 'unknown',
    attempt_count INT NOT NULL DEFAULT 0,
    last_call_at TIMESTAMPTZ,
    next_follow_up_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Devices (Addendum Sec 7)
CREATE TABLE IF NOT EXISTS devices (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    profile_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    device_label TEXT,
    app_version TEXT,
    last_sync_at TIMESTAMPTZ,
    permissions_ok BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Dial Attempts (Addendum Sec 7)
CREATE TABLE IF NOT EXISTS dial_attempts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    lead_id UUID NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    caller_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    device_id UUID REFERENCES devices(id) ON DELETE SET NULL,
    dialed_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    status dial_attempt_status NOT NULL DEFAULT 'open',
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Partial index: at most one open dial attempt per caller (Call Lock)
CREATE UNIQUE INDEX IF NOT EXISTS one_open_dial_attempt_per_caller 
    ON dial_attempts(caller_id) 
    WHERE status = 'open';

-- Device Call Log Entries (Addendum Sec 7, append-only)
CREATE TABLE IF NOT EXISTS device_call_log_entries (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dial_attempt_id UUID REFERENCES dial_attempts(id) ON DELETE SET NULL,
    device_id UUID NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    number_e164 TEXT NOT NULL,
    call_type device_call_type NOT NULL,
    started_at TIMESTAMPTZ NOT NULL,
    duration_secs INT NOT NULL DEFAULT 0,
    sim_slot TEXT,
    uploaded_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    clock_skew_secs INT NOT NULL DEFAULT 0,
    dedupe_key TEXT NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Calls (Unified with Addendum: source = device_log default, provider columns nullable)
CREATE TABLE IF NOT EXISTS calls (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    lead_id UUID NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    caller_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    device_id UUID REFERENCES devices(id) ON DELETE SET NULL,
    device_call_log_entry_id UUID REFERENCES device_call_log_entries(id) ON DELETE SET NULL,
    source call_source NOT NULL DEFAULT 'device_log',
    provider TEXT,
    provider_call_id TEXT UNIQUE,
    virtual_number TEXT,
    status call_status NOT NULL DEFAULT 'initiated',
    initiated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    caller_answered_at TIMESTAMPTZ,
    client_answered_at TIMESTAMPTZ,
    ended_at TIMESTAMPTZ,
    caller_leg_secs INT,
    client_leg_secs INT,
    talk_secs INT NOT NULL DEFAULT 0,
    end_reason TEXT,
    recording_path TEXT,
    cost_estimate NUMERIC,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Reasons (Owner configurable)
CREATE TABLE IF NOT EXISTS reasons (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    outcome disposition_outcome NOT NULL,
    label TEXT NOT NULL,
    sort_order INT NOT NULL DEFAULT 0,
    is_active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Dispositions (One per closed call, immutable once saved)
CREATE TABLE IF NOT EXISTS dispositions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    call_id UUID NOT NULL UNIQUE REFERENCES calls(id) ON DELETE CASCADE,
    lead_id UUID NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    caller_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    connected BOOLEAN NOT NULL,
    caller_claimed_connected BOOLEAN,
    outcome disposition_outcome NOT NULL,
    reason_ids UUID[] NOT NULL DEFAULT '{}',
    other_reason_text TEXT,
    note TEXT,
    submitted_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    seconds_after_call_end INT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Follow-ups
CREATE TABLE IF NOT EXISTS follow_ups (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    lead_id UUID NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    assigned_to UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    due_at TIMESTAMPTZ NOT NULL,
    type follow_up_type NOT NULL,
    status follow_up_status NOT NULL DEFAULT 'open',
    source_disposition_id UUID REFERENCES dispositions(id) ON DELETE SET NULL,
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Flags (Verification & anomaly flags)
CREATE TABLE IF NOT EXISTS flags (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    call_id UUID REFERENCES calls(id) ON DELETE SET NULL,
    caller_id UUID NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    dial_attempt_id UUID REFERENCES dial_attempts(id) ON DELETE SET NULL,
    rule_code TEXT NOT NULL,
    severity flag_severity NOT NULL DEFAULT 'warn',
    details JSONB NOT NULL DEFAULT '{}'::jsonb,
    status flag_status NOT NULL DEFAULT 'open',
    reviewed_by UUID REFERENCES profiles(id) ON DELETE SET NULL,
    review_note TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now()),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Audit Log (append-only)
CREATE TABLE IF NOT EXISTS audit_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    actor_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
    action TEXT NOT NULL,
    entity_type TEXT NOT NULL,
    entity_id UUID,
    before_state JSONB,
    after_state JSONB,
    ip_address TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Settings
CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value JSONB NOT NULL,
    description TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc'::text, now())
);

-- Indexes for performance
CREATE INDEX IF NOT EXISTS idx_leads_assigned_status ON leads(assigned_to, status);
CREATE INDEX IF NOT EXISTS idx_leads_phone ON leads(phone_e164);
CREATE INDEX IF NOT EXISTS idx_calls_caller_initiated ON calls(caller_id, initiated_at DESC);
CREATE INDEX IF NOT EXISTS idx_calls_lead ON calls(lead_id);
CREATE INDEX IF NOT EXISTS idx_dispositions_submitted ON dispositions(submitted_at);
CREATE INDEX IF NOT EXISTS idx_device_call_log_device ON device_call_log_entries(device_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_flags_status_severity ON flags(status, severity);
CREATE INDEX IF NOT EXISTS idx_dial_attempts_caller_status ON dial_attempts(caller_id, status);

-- Trigger: Immutability for dispositions
CREATE OR REPLACE FUNCTION prevent_disposition_update_delete()
RETURNS TRIGGER AS $$
BEGIN
    RAISE EXCEPTION 'Dispositions are immutable and cannot be updated or deleted.';
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_dispositions_immutable ON dispositions;
CREATE TRIGGER trg_dispositions_immutable
    BEFORE UPDATE OR DELETE ON dispositions
    FOR EACH ROW
    EXECUTE FUNCTION prevent_disposition_update_delete();

-- Trigger: Immutability for audit_log
CREATE OR REPLACE FUNCTION prevent_audit_log_update_delete()
RETURNS TRIGGER AS $$
BEGIN
    RAISE EXCEPTION 'Audit log entries are immutable.';
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_audit_log_immutable ON audit_log;
CREATE TRIGGER trg_audit_log_immutable
    BEFORE UPDATE OR DELETE ON audit_log
    FOR EACH ROW
    EXECUTE FUNCTION prevent_audit_log_update_delete();

-- ============================================================================
-- PART 2: ROW LEVEL SECURITY (20261017000002_row_level_security.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_current_user_role()
RETURNS user_role AS $$
    SELECT role FROM public.profiles WHERE id = auth.uid();
$$ LANGUAGE sql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN AS $$
    SELECT COALESCE((public.get_current_user_role() = 'owner'), false);
$$ LANGUAGE sql STABLE SECURITY DEFINER;

-- Enable RLS
ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE lead_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE leads ENABLE ROW LEVEL SECURITY;
ALTER TABLE devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE dial_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE device_call_log_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE calls ENABLE ROW LEVEL SECURITY;
ALTER TABLE reasons ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispositions ENABLE ROW LEVEL SECURITY;
ALTER TABLE follow_ups ENABLE ROW LEVEL SECURITY;
ALTER TABLE flags ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE settings ENABLE ROW LEVEL SECURITY;

-- Clean existing policies for idempotency
DO $$ 
DECLARE
    r RECORD;
BEGIN
    FOR r IN (
        SELECT policyname, tablename 
        FROM pg_policies 
        WHERE schemaname = 'public'
    ) LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I', r.policyname, r.tablename);
    END LOOP;
END $$;

-- PROFILES POLICIES
CREATE POLICY "Owners full access on profiles"
    ON profiles FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view own profile"
    ON profiles FOR SELECT
    TO authenticated
    USING (id = auth.uid());

CREATE POLICY "Callers can update own profile"
    ON profiles FOR UPDATE
    TO authenticated
    USING (id = auth.uid())
    WITH CHECK (id = auth.uid() AND role = (SELECT role FROM profiles WHERE id = auth.uid()));

-- LEAD BATCHES POLICIES
CREATE POLICY "Owners full access on lead_batches"
    ON lead_batches FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

-- LEADS POLICIES
CREATE POLICY "Owners full access on leads"
    ON leads FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can only view assigned leads"
    ON leads FOR SELECT
    TO authenticated
    USING (assigned_to = auth.uid());

-- DEVICES POLICIES
CREATE POLICY "Owners full access on devices"
    ON devices FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view own devices"
    ON devices FOR SELECT
    TO authenticated
    USING (profile_id = auth.uid());

CREATE POLICY "Callers can insert own devices"
    ON devices FOR INSERT
    TO authenticated
    WITH CHECK (profile_id = auth.uid());

CREATE POLICY "Callers can update own devices"
    ON devices FOR UPDATE
    TO authenticated
    USING (profile_id = auth.uid())
    WITH CHECK (profile_id = auth.uid());

-- DIAL ATTEMPTS POLICIES
CREATE POLICY "Owners full access on dial_attempts"
    ON dial_attempts FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view own dial_attempts"
    ON dial_attempts FOR SELECT
    TO authenticated
    USING (caller_id = auth.uid());

CREATE POLICY "Callers can insert own dial_attempts"
    ON dial_attempts FOR INSERT
    TO authenticated
    WITH CHECK (caller_id = auth.uid());

-- DEVICE CALL LOG ENTRIES POLICIES
CREATE POLICY "Owners full access on device_call_log_entries"
    ON device_call_log_entries FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view own device_call_log_entries"
    ON device_call_log_entries FOR SELECT
    TO authenticated
    USING (device_id IN (SELECT id FROM devices WHERE profile_id = auth.uid()));

-- CALLS POLICIES
CREATE POLICY "Owners full access on calls"
    ON calls FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view own calls"
    ON calls FOR SELECT
    TO authenticated
    USING (caller_id = auth.uid());

-- REASONS POLICIES
CREATE POLICY "Authenticated users can view active reasons"
    ON reasons FOR SELECT
    TO authenticated
    USING (is_active = true OR public.is_owner());

CREATE POLICY "Owners can manage reasons"
    ON reasons FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

-- DISPOSITIONS POLICIES
CREATE POLICY "Owners can view all dispositions"
    ON dispositions FOR SELECT
    TO authenticated
    USING (public.is_owner());

CREATE POLICY "Callers can view own dispositions"
    ON dispositions FOR SELECT
    TO authenticated
    USING (caller_id = auth.uid());

-- FOLLOW-UPS POLICIES
CREATE POLICY "Owners full access on follow_ups"
    ON follow_ups FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

CREATE POLICY "Callers can view assigned follow_ups"
    ON follow_ups FOR SELECT
    TO authenticated
    USING (assigned_to = auth.uid());

CREATE POLICY "Callers can update assigned follow_ups"
    ON follow_ups FOR UPDATE
    TO authenticated
    USING (assigned_to = auth.uid())
    WITH CHECK (assigned_to = auth.uid());

-- FLAGS POLICIES
CREATE POLICY "Owners full access on flags"
    ON flags FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

-- AUDIT LOG POLICIES
CREATE POLICY "Owners can view audit_log"
    ON audit_log FOR SELECT
    TO authenticated
    USING (public.is_owner());

-- SETTINGS POLICIES
CREATE POLICY "Authenticated users can view settings"
    ON settings FOR SELECT
    TO authenticated
    USING (true);

CREATE POLICY "Owners can manage settings"
    ON settings FOR ALL
    TO authenticated
    USING (public.is_owner())
    WITH CHECK (public.is_owner());

-- ============================================================================
-- PART 3: SEED REASONS & SETTINGS (20261017000003_seed_reasons.sql)
-- ============================================================================

INSERT INTO settings (key, value, description) VALUES
    ('min_talk_seconds', '10'::jsonb, 'Minimum call duration in seconds to count as connected'),
    ('daily_attempt_limit', '3'::jsonb, 'Maximum call attempts per lead per day'),
    ('calling_hours', '{"start": "09:00", "end": "19:00", "timezone": "Asia/Kolkata"}'::jsonb, 'Configured outbound calling hours window'),
    ('flag_thresholds', '{"short_call_sec": 10, "clock_skew_sec": 120, "slow_dialog_sec": 300}'::jsonb, 'Verification thresholds for automated anomaly detection')
ON CONFLICT (key) DO UPDATE SET
    value = EXCLUDED.value,
    description = EXCLUDED.description,
    updated_at = timezone('utc'::text, now());

-- Seed Default Reasons (Section 10.2)
DELETE FROM reasons;

-- Interested Reasons
INSERT INTO reasons (outcome, label, sort_order, is_active) VALUES
    ('interested', 'Wants pricing / proposal', 1, true),
    ('interested', 'Wants a demo or meeting', 2, true),
    ('interested', 'Needs to discuss with team or partner', 3, true),
    ('interested', 'Currently looking for influencer marketing', 4, true),
    ('interested', 'Asked for a callback at a specific time', 5, true),
    ('interested', 'Referred to another decision maker', 6, true);

-- Not Interested Reasons
INSERT INTO reasons (outcome, label, sort_order, is_active) VALUES
    ('not_interested', 'Budget constraints', 1, true),
    ('not_interested', 'Already has an agency or in-house team', 2, true),
    ('not_interested', 'No need right now', 3, true),
    ('not_interested', 'Bad timing, try later', 4, true),
    ('not_interested', 'Not the decision maker, no referral', 5, true),
    ('not_interested', 'Unhappy with influencer marketing', 6, true),
    ('not_interested', 'Asked not to be contacted again', 7, true);

-- Not Connected Reasons
INSERT INTO reasons (outcome, label, sort_order, is_active) VALUES
    ('not_connected', 'No answer', 1, true),
    ('not_connected', 'Busy', 2, true),
    ('not_connected', 'Switched off or unreachable', 3, true),
    ('not_connected', 'Wrong or invalid number', 4, true),
    ('not_connected', 'Voicemail', 5, true),
    ('not_connected', 'Call dropped', 6, true);

-- ============================================================================
-- PART 4: FUNCTIONS & TRIGGERS (20261017000004_functions_and_triggers.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER 
LANGUAGE plpgsql 
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
    INSERT INTO public.profiles (
        id,
        full_name,
        email,
        role,
        mobile_e164,
        is_active
    ) VALUES (
        NEW.id,
        COALESCE(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
        NEW.email,
        COALESCE((NEW.raw_user_meta_data->>'role')::public.user_role, 'caller'::public.user_role),
        NULLIF(NEW.raw_user_meta_data->>'mobile_e164', ''),
        true
    )
    ON CONFLICT (id) DO UPDATE SET
        full_name = EXCLUDED.full_name,
        email = EXCLUDED.email,
        updated_at = timezone('utc'::text, now());

    RETURN NEW;
EXCEPTION WHEN OTHERS THEN
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
    AFTER INSERT OR UPDATE OF email, raw_user_meta_data ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_new_user();

-- Secure RPC to start a Dial Attempt (Enforces Call Lock & Assignment)
CREATE OR REPLACE FUNCTION public.start_dial_attempt(
    p_lead_id UUID,
    p_device_id UUID DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID;
    v_lead RECORD;
    v_open_attempt_id UUID;
    v_new_attempt_id UUID;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    -- Check if caller already has an open dial attempt (Call Lock)
    SELECT id INTO v_open_attempt_id
    FROM dial_attempts
    WHERE caller_id = v_caller_id AND status = 'open'
    LIMIT 1;

    IF v_open_attempt_id IS NOT NULL THEN
        RAISE EXCEPTION 'CALL_LOCKED: You have an open dial attempt (%) awaiting completion.', v_open_attempt_id;
    END IF;

    -- Check lead exists and is assigned to caller (or caller is owner)
    SELECT * INTO v_lead
    FROM leads
    WHERE id = p_lead_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.';
    END IF;

    IF v_lead.status = 'do_not_call' THEN
        RAISE EXCEPTION 'Lead is marked as Do Not Call.';
    END IF;

    IF v_lead.assigned_to != v_caller_id AND NOT public.is_owner() THEN
        RAISE EXCEPTION 'Lead is not assigned to you.';
    END IF;

    -- Insert dial attempt
    INSERT INTO dial_attempts (
        lead_id,
        caller_id,
        device_id,
        dialed_at,
        status
    ) VALUES (
        p_lead_id,
        v_caller_id,
        p_device_id,
        timezone('utc'::text, now()),
        'open'
    )
    RETURNING id INTO v_new_attempt_id;

    -- Update lead status to in_progress if currently assigned
    IF v_lead.status = 'assigned' OR v_lead.status = 'new' THEN
        UPDATE leads SET status = 'in_progress', updated_at = timezone('utc'::text, now()) WHERE id = p_lead_id;
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'dial_attempt_id', v_new_attempt_id,
        'phone_e164', v_lead.phone_e164
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Secure RPC to submit Matched Call Log Entry + Post-Call Dialog
CREATE OR REPLACE FUNCTION public.submit_call_dialog(
    p_dial_attempt_id UUID,
    p_device_id UUID,
    p_number_e164 TEXT,
    p_call_type device_call_type,
    p_started_at TIMESTAMPTZ,
    p_duration_secs INT,
    p_sim_slot TEXT,
    p_clock_skew_secs INT,
    p_caller_claimed_connected BOOLEAN,
    p_outcome disposition_outcome,
    p_reason_ids UUID[],
    p_other_reason_text TEXT DEFAULT NULL,
    p_note TEXT DEFAULT NULL,
    p_seconds_after_call_end INT DEFAULT NULL,
    p_follow_up_due_at TIMESTAMPTZ DEFAULT NULL,
    p_follow_up_type follow_up_type DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID;
    v_attempt RECORD;
    v_min_talk_secs INT;
    v_connected BOOLEAN;
    v_dedupe_key TEXT;
    v_log_entry_id UUID;
    v_call_id UUID;
    v_disp_id UUID;
    v_new_lead_status lead_status;
    v_has_dnc_reason BOOLEAN := false;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    SELECT * INTO v_attempt
    FROM dial_attempts
    WHERE id = p_dial_attempt_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Dial attempt not found.';
    END IF;

    IF v_attempt.caller_id != v_caller_id AND NOT public.is_owner() THEN
        RAISE EXCEPTION 'Dial attempt does not belong to you.';
    END IF;

    SELECT COALESCE((value)::int, 10) INTO v_min_talk_secs
    FROM settings
    WHERE key = 'min_talk_seconds';
    IF v_min_talk_secs IS NULL THEN v_min_talk_secs := 10; END IF;

    -- Evaluate connected status (Addendum Sec 5.1 & user override: 10s min)
    v_connected := (p_call_type = 'outgoing' AND p_duration_secs >= v_min_talk_secs);

    IF NOT v_connected AND p_outcome = 'interested' THEN
        RAISE EXCEPTION 'Cannot claim interested on a call that did not connect.';
    END IF;

    -- 1. Insert into device_call_log_entries (deduped)
    v_dedupe_key := p_device_id::text || '_' || p_number_e164 || '_' || extract(epoch from p_started_at)::text || '_' || p_duration_secs::text;
    
    INSERT INTO device_call_log_entries (
        dial_attempt_id,
        device_id,
        number_e164,
        call_type,
        started_at,
        duration_secs,
        sim_slot,
        uploaded_at,
        clock_skew_secs,
        dedupe_key
    ) VALUES (
        p_dial_attempt_id,
        p_device_id,
        p_number_e164,
        p_call_type,
        p_started_at,
        p_duration_secs,
        p_sim_slot,
        timezone('utc'::text, now()),
        p_clock_skew_secs,
        v_dedupe_key
    )
    ON CONFLICT (dedupe_key) DO UPDATE SET
        dial_attempt_id = EXCLUDED.dial_attempt_id
    RETURNING id INTO v_log_entry_id;

    -- 2. Insert into calls
    INSERT INTO calls (
        lead_id,
        caller_id,
        device_id,
        device_call_log_entry_id,
        source,
        status,
        initiated_at,
        ended_at,
        talk_secs
    ) VALUES (
        v_attempt.lead_id,
        v_caller_id,
        p_device_id,
        v_log_entry_id,
        'device_log',
        'closed',
        v_attempt.dialed_at,
        p_started_at + (p_duration_secs * interval '1 second'),
        p_duration_secs
    )
    RETURNING id INTO v_call_id;

    -- 3. Insert immutable disposition
    INSERT INTO dispositions (
        call_id,
        lead_id,
        caller_id,
        connected,
        caller_claimed_connected,
        outcome,
        reason_ids,
        other_reason_text,
        note,
        submitted_at,
        seconds_after_call_end
    ) VALUES (
        v_call_id,
        v_attempt.lead_id,
        v_caller_id,
        v_connected,
        p_caller_claimed_connected,
        p_outcome,
        p_reason_ids,
        p_other_reason_text,
        p_note,
        timezone('utc'::text, now()),
        p_seconds_after_call_end
    )
    RETURNING id INTO v_disp_id;

    -- Check if DNC reason selected
    SELECT EXISTS (
        SELECT 1 FROM reasons 
        WHERE id = ANY(p_reason_ids) AND label ILIKE '%not to be contacted%'
    ) INTO v_has_dnc_reason;

    IF v_has_dnc_reason THEN
        v_new_lead_status := 'do_not_call';
    ELSIF p_outcome = 'interested' THEN
        IF p_follow_up_due_at IS NOT NULL THEN
            v_new_lead_status := 'follow_up';
        ELSE
            v_new_lead_status := 'interested';
        END IF;
    ELSIF p_outcome = 'not_interested' THEN
        v_new_lead_status := 'not_interested';
    ELSE
        v_new_lead_status := 'called';
    END IF;

    -- 4. Update Lead
    UPDATE leads SET
        status = v_new_lead_status,
        attempt_count = attempt_count + 1,
        last_call_at = timezone('utc'::text, now()),
        next_follow_up_at = p_follow_up_due_at,
        updated_at = timezone('utc'::text, now())
    WHERE id = v_attempt.lead_id;

    -- 5. Insert Follow-up if scheduled
    IF p_outcome = 'interested' AND p_follow_up_due_at IS NOT NULL AND p_follow_up_type IS NOT NULL THEN
        INSERT INTO follow_ups (
            lead_id,
            assigned_to,
            due_at,
            type,
            status,
            source_disposition_id,
            notes
        ) VALUES (
            v_attempt.lead_id,
            v_caller_id,
            p_follow_up_due_at,
            p_follow_up_type,
            'open',
            v_disp_id,
            p_note
        );
    END IF;

    -- 6. Close the dial attempt
    UPDATE dial_attempts SET
        status = 'closed',
        updated_at = timezone('utc'::text, now())
    WHERE id = p_dial_attempt_id;

    -- 7. Verification Flags
    IF p_caller_claimed_connected AND NOT v_connected THEN
        INSERT INTO flags (call_id, caller_id, dial_attempt_id, rule_code, severity, details)
        VALUES (v_call_id, v_caller_id, p_dial_attempt_id, 'CLAIM_MISMATCH', 'high', 
            jsonb_build_object('claimed', true, 'duration_secs', p_duration_secs, 'min_threshold', v_min_talk_secs));
    END IF;

    IF p_outcome = 'interested' AND p_duration_secs < v_min_talk_secs THEN
        INSERT INTO flags (call_id, caller_id, dial_attempt_id, rule_code, severity, details)
        VALUES (v_call_id, v_caller_id, p_dial_attempt_id, 'SHORT_INTERESTED', 'warn',
            jsonb_build_object('duration_secs', p_duration_secs, 'outcome', 'interested'));
    END IF;

    IF abs(p_clock_skew_secs) > 120 THEN
        INSERT INTO flags (call_id, caller_id, dial_attempt_id, rule_code, severity, details)
        VALUES (v_call_id, v_caller_id, p_dial_attempt_id, 'CLOCK_SKEW', 'high',
            jsonb_build_object('skew_secs', p_clock_skew_secs));
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'call_id', v_call_id,
        'disposition_id', v_disp_id,
        'connected', v_connected,
        'status', 'closed'
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- ============================================================================
-- PART 6: CORPORATE FEATURES (20261018_corporate_features.sql)
-- ============================================================================

-- 1. Community Team Chatbox
CREATE TABLE IF NOT EXISTS public.team_messages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    sender_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    sender_name TEXT NOT NULL,
    sender_role TEXT NOT NULL DEFAULT 'caller',
    content TEXT NOT NULL,
    is_announcement BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_team_messages_created_at ON public.team_messages(created_at DESC);

ALTER TABLE public.team_messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "team_messages_select_authenticated"
ON public.team_messages FOR SELECT
TO authenticated
USING (true);

CREATE POLICY "team_messages_insert_own"
ON public.team_messages FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = sender_id);

CREATE POLICY "team_messages_delete_owner"
ON public.team_messages FOR DELETE
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.profiles 
        WHERE id = auth.uid() AND role = 'owner'
    )
);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables 
        WHERE pubname = 'supabase_realtime' AND tablename = 'team_messages'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.team_messages;
    END IF;
END $$;

-- 2. Employee Profile Self-Update Policy
DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;

CREATE POLICY "profiles_update_own"
ON public.profiles FOR UPDATE
TO authenticated
USING (auth.uid() = id)
WITH CHECK (
    auth.uid() = id
    AND (
        (role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid()) 
         AND is_active = (SELECT p.is_active FROM public.profiles p WHERE p.id = auth.uid()))
        OR (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid()) = 'owner'
    )
);

-- 3. Mandatory 2-Hour Daily Work Quota (Interpretation A)
CREATE TABLE IF NOT EXISTS public.caller_work_sessions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    caller_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    session_date DATE NOT NULL DEFAULT CURRENT_DATE,
    started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    ended_at TIMESTAMPTZ,
    duration_seconds INTEGER NOT NULL DEFAULT 0,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_caller_work_sessions_caller_date 
ON public.caller_work_sessions(caller_id, session_date);

ALTER TABLE public.caller_work_sessions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "caller_work_sessions_select"
ON public.caller_work_sessions FOR SELECT
TO authenticated
USING (
    auth.uid() = caller_id 
    OR EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'owner')
);

CREATE POLICY "caller_work_sessions_insert"
ON public.caller_work_sessions FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = caller_id);

CREATE POLICY "caller_work_sessions_update"
ON public.caller_work_sessions FOR UPDATE
TO authenticated
USING (auth.uid() = caller_id)
WITH CHECK (auth.uid() = caller_id);

CREATE OR REPLACE FUNCTION public.clock_in()
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_session_id UUID;
    v_active_session RECORD;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    SELECT * INTO v_active_session
    FROM public.caller_work_sessions
    WHERE caller_id = v_caller_id 
      AND session_date = CURRENT_DATE 
      AND is_active = TRUE
    ORDER BY started_at DESC
    LIMIT 1;

    IF FOUND THEN
        RETURN json_build_object(
            'success', true, 
            'session_id', v_active_session.id, 
            'message', 'Resumed existing session',
            'started_at', v_active_session.started_at
        );
    END IF;

    INSERT INTO public.caller_work_sessions (caller_id, session_date, started_at, is_active)
    VALUES (v_caller_id, CURRENT_DATE, now(), TRUE)
    RETURNING id INTO v_session_id;

    RETURN json_build_object(
        'success', true, 
        'session_id', v_session_id, 
        'message', 'Clocked in successfully',
        'started_at', now()
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.clock_out(p_session_id UUID)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_duration INTEGER;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    UPDATE public.caller_work_sessions
    SET 
        ended_at = now(),
        duration_seconds = GREATEST(0, EXTRACT(EPOCH FROM (now() - started_at))::INTEGER),
        is_active = FALSE
    WHERE id = p_session_id AND caller_id = v_caller_id
    RETURNING duration_seconds INTO v_duration;

    RETURN json_build_object(
        'success', true, 
        'duration_seconds', COALESCE(v_duration, 0),
        'message', 'Clocked out successfully'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_daily_caller_quota(p_caller_id UUID DEFAULT NULL, p_date DATE DEFAULT CURRENT_DATE)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
    v_target_caller_id UUID := COALESCE(p_caller_id, auth.uid());
    v_active_seconds INTEGER := 0;
    v_talk_seconds INTEGER := 0;
    v_target_seconds CONSTANT INTEGER := 7200;
    v_progress_pct NUMERIC;
    v_is_clocked_in BOOLEAN := FALSE;
    v_current_session_id UUID;
    v_active_session RECORD;
BEGIN
    IF v_target_caller_id IS NULL THEN
        RAISE EXCEPTION 'Caller ID required';
    END IF;

    SELECT COALESCE(SUM(duration_seconds), 0)
    INTO v_active_seconds
    FROM public.caller_work_sessions
    WHERE caller_id = v_target_caller_id 
      AND session_date = p_date 
      AND is_active = FALSE;

    SELECT id, started_at INTO v_active_session
    FROM public.caller_work_sessions
    WHERE caller_id = v_target_caller_id 
      AND session_date = p_date 
      AND is_active = TRUE
    ORDER BY started_at DESC
    LIMIT 1;

    IF FOUND THEN
        v_is_clocked_in := TRUE;
        v_current_session_id := v_active_session.id;
        v_active_seconds := v_active_seconds + GREATEST(0, EXTRACT(EPOCH FROM (now() - v_active_session.started_at))::INTEGER);
    END IF;

    SELECT COALESCE(SUM(actual_duration_seconds), 0)
    INTO v_talk_seconds
    FROM public.calls
    WHERE caller_id = v_target_caller_id 
      AND started_at::DATE = p_date;

    v_progress_pct := ROUND(LEAST(100.0, (v_active_seconds::NUMERIC / v_target_seconds::NUMERIC) * 100), 1);

    RETURN json_build_object(
        'caller_id', v_target_caller_id,
        'date', p_date,
        'active_seconds', v_active_seconds,
        'talk_seconds', v_talk_seconds,
        'target_seconds', v_target_seconds,
        'progress_pct', v_progress_pct,
        'quota_met', (v_active_seconds >= v_target_seconds),
        'is_clocked_in', v_is_clocked_in,
        'current_session_id', v_current_session_id
    );
END;
$$;

-- 4. Corporate Pitch Scripts & Objection Cheat-Sheet
CREATE TABLE IF NOT EXISTS public.pitch_scripts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    category TEXT NOT NULL CHECK (category IN ('pitch', 'objection', 'closing')),
    lead_stage TEXT NOT NULL DEFAULT 'general',
    content TEXT NOT NULL,
    display_order INTEGER NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.pitch_scripts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "pitch_scripts_select_all"
ON public.pitch_scripts FOR SELECT
TO authenticated
USING (true);

CREATE POLICY "pitch_scripts_owner_modify"
ON public.pitch_scripts FOR ALL
TO authenticated
USING (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'owner'))
WITH CHECK (EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'owner'));

INSERT INTO public.pitch_scripts (title, category, lead_stage, content, display_order)
VALUES
(
    'Elevator Pitch Opener',
    'pitch',
    'cold',
    'Hi [Lead Name], this is [Caller Name] from Zion. I noticed your recent work in [City/Field], and I''m reaching out because we help companies like yours increase qualified leads by 3x without increasing ad spend. Do you have 60 seconds for a quick intro?',
    1
),
(
    'Objection: "Not Interested Right Now"',
    'objection',
    'cold',
    'I completely understand, [Lead Name]. Most of our current high-performing clients said the exact same thing before seeing our 5-minute case study. Would you be open to just seeing how we increased conversions for similar brands, with zero commitment?',
    2
),
(
    'Objection: "Send Me an Email / Brochure"',
    'objection',
    'cold',
    'I''d love to send that over! So I don''t clutter your inbox with irrelevant slides, what is the single biggest priority your team is trying to solve this month?',
    3
),
(
    'Objection: "Already Working with an Agency"',
    'objection',
    'cold',
    'That''s fantastic! We actually work alongside existing teams as performance accelerators. When is your next performance review with them? I''d love to share an audit of untapped revenue areas they might have missed.',
    4
),
(
    'Closing: 10-Minute Discovery Call',
    'closing',
    'interested',
    'It sounds like this would be a high-leverage fit for your roadmap. I''d love to put you in touch with our senior media strategist for a quick 10-minute discovery call. Does Tuesday at 3:00 PM or Wednesday at 11:30 AM work better for you?',
    5
)
ON CONFLICT DO NOTHING;


-- ============================================================================
-- PART 6: SECURITY, QUOTA & AUDIT HARDENING (20261019000001_security_quota_audit_hardening.sql)
-- ============================================================================

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_enum 
        WHERE enumtypid = 'public.call_source'::regtype AND enumlabel = 'manual'
    ) THEN
        ALTER TYPE public.call_source ADD VALUE 'manual';
    END IF;
END $$;

INSERT INTO public.settings (key, value, description)
VALUES (
    'workday_timezone',
    '"Asia/Kolkata"'::jsonb,
    'Authoritative business timezone for daily quota and reporting'
) ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.get_current_user_role()
RETURNS user_role AS $$
    SELECT role FROM public.profiles WHERE id = auth.uid();
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp;

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN AS $$
    SELECT COALESCE((public.get_current_user_role() = 'owner'), false);
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp;

CREATE OR REPLACE FUNCTION public.get_workday_timezone()
RETURNS TEXT AS $$
DECLARE
    v_tz TEXT;
BEGIN
    SELECT (value #>> '{}') INTO v_tz FROM public.settings WHERE key = 'workday_timezone';
    RETURN COALESCE(v_tz, 'Asia/Kolkata');
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP POLICY IF EXISTS "Callers can update own profile" ON public.profiles;
DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
DROP POLICY IF EXISTS "profiles_update_self_or_owner" ON public.profiles;

CREATE POLICY "profiles_update_self_or_owner"
ON public.profiles FOR UPDATE
TO authenticated
USING (id = auth.uid() OR public.is_owner())
WITH CHECK (id = auth.uid() OR public.is_owner());

CREATE OR REPLACE FUNCTION public.trg_enforce_profile_immutability()
RETURNS TRIGGER AS $$
BEGIN
    IF public.is_owner() THEN
        RETURN NEW;
    END IF;

    IF NEW.role IS DISTINCT FROM OLD.role THEN
        RAISE EXCEPTION 'Security violation: Callers cannot alter user roles.';
    END IF;

    IF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
        RAISE EXCEPTION 'Security violation: Callers cannot alter active account status.';
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id THEN
        RAISE EXCEPTION 'Security violation: User identifier is immutable.';
    END IF;

    IF NEW.email IS DISTINCT FROM OLD.email THEN
        RAISE EXCEPTION 'Security violation: Profile email must be updated via auth provider.';
    END IF;

    IF NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Security violation: Profile creation timestamp is immutable.';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP TRIGGER IF EXISTS trg_protect_profile_columns ON public.profiles;
CREATE TRIGGER trg_protect_profile_columns
    BEFORE UPDATE ON public.profiles
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_enforce_profile_immutability();

DROP POLICY IF EXISTS "caller_work_sessions_insert" ON public.caller_work_sessions;
DROP POLICY IF EXISTS "caller_work_sessions_update" ON public.caller_work_sessions;
DROP POLICY IF EXISTS "caller_work_sessions_owner_manage" ON public.caller_work_sessions;

CREATE POLICY "caller_work_sessions_owner_manage"
ON public.caller_work_sessions FOR ALL
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

DROP INDEX IF EXISTS idx_one_active_work_session_per_caller;
CREATE UNIQUE INDEX IF NOT EXISTS one_active_work_session_per_caller
ON public.caller_work_sessions (caller_id)
WHERE is_active = TRUE;

CREATE OR REPLACE FUNCTION public.clock_in()
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_session_id UUID;
    v_active_session RECORD;
    v_tz TEXT;
    v_today DATE;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    v_tz := public.get_workday_timezone();
    v_today := (now() AT TIME ZONE v_tz)::DATE;

    SELECT * INTO v_active_session
    FROM public.caller_work_sessions
    WHERE caller_id = v_caller_id 
      AND is_active = TRUE
    ORDER BY started_at DESC
    LIMIT 1;

    IF FOUND THEN
        IF (now() - v_active_session.started_at) > interval '14 hours' THEN
            UPDATE public.caller_work_sessions
            SET 
                ended_at = v_active_session.started_at + interval '8 hours',
                duration_seconds = 28800,
                is_active = FALSE
            WHERE id = v_active_session.id;
        ELSE
            RETURN json_build_object(
                'success', true, 
                'session_id', v_active_session.id, 
                'message', 'Resumed existing active work session',
                'started_at', v_active_session.started_at
            );
        END IF;
    END IF;

    INSERT INTO public.caller_work_sessions (
        caller_id, 
        session_date, 
        started_at, 
        is_active, 
        duration_seconds
    )
    VALUES (
        v_caller_id, 
        v_today, 
        now(), 
        TRUE, 
        0
    )
    RETURNING id INTO v_session_id;

    RETURN json_build_object(
        'success', true, 
        'session_id', v_session_id, 
        'message', 'Clocked in successfully',
        'started_at', now()
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.clock_out(p_session_id UUID DEFAULT NULL)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_session RECORD;
    v_duration INTEGER;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF p_session_id IS NOT NULL THEN
        SELECT * INTO v_session
        FROM public.caller_work_sessions
        WHERE id = p_session_id AND caller_id = v_caller_id AND is_active = TRUE;
    ELSE
        SELECT * INTO v_session
        FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = TRUE
        ORDER BY started_at DESC
        LIMIT 1;
    END IF;

    IF NOT FOUND THEN
        RETURN json_build_object(
            'success', false,
            'message', 'No active work session found to clock out.'
        );
    END IF;

    v_duration := GREATEST(0, EXTRACT(EPOCH FROM (now() - v_session.started_at))::INTEGER);

    UPDATE public.caller_work_sessions
    SET 
        ended_at = now(),
        duration_seconds = v_duration,
        is_active = FALSE
    WHERE id = v_session.id;

    RETURN json_build_object(
        'success', true, 
        'session_id', v_session.id,
        'duration_seconds', v_duration,
        'message', 'Clocked out successfully'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_daily_caller_quota(
    p_caller_id UUID DEFAULT NULL, 
    p_date DATE DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_requesting_id UUID := auth.uid();
    v_target_caller_id UUID;
    v_tz TEXT;
    v_workday_date DATE;
    v_day_start TIMESTAMPTZ;
    v_day_end TIMESTAMPTZ;
    v_active_seconds INTEGER := 0;
    v_talk_seconds INTEGER := 0;
    v_target_seconds CONSTANT INTEGER := 7200;
    v_progress_pct NUMERIC;
    v_is_clocked_in BOOLEAN := FALSE;
    v_current_session_id UUID;
    v_session RECORD;
    v_overlap_sec INTEGER;
BEGIN
    IF v_requesting_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF p_caller_id IS NOT NULL AND p_caller_id != v_requesting_id THEN
        IF NOT public.is_owner() THEN
            RAISE EXCEPTION 'Access denied: Callers may only inspect their own daily quota.';
        END IF;
        v_target_caller_id := p_caller_id;
    ELSE
        v_target_caller_id := COALESCE(p_caller_id, v_requesting_id);
    END IF;

    v_tz := public.get_workday_timezone();
    v_workday_date := COALESCE(p_date, (now() AT TIME ZONE v_tz)::DATE);

    v_day_start := (v_workday_date::text || ' 00:00:00')::timestamp AT TIME ZONE v_tz;
    v_day_end := (v_workday_date::text || ' 23:59:59.999999')::timestamp AT TIME ZONE v_tz;

    FOR v_session IN 
        SELECT 
            id, 
            started_at, 
            COALESCE(ended_at, now()) AS effective_end,
            is_active
        FROM public.caller_work_sessions
        WHERE caller_id = v_target_caller_id
          AND started_at <= v_day_end
          AND COALESCE(ended_at, now()) >= v_day_start
    LOOP
        v_overlap_sec := GREATEST(0, EXTRACT(EPOCH FROM (
            LEAST(v_session.effective_end, v_day_end) - GREATEST(v_session.started_at, v_day_start)
        ))::INTEGER);
        
        v_active_seconds := v_active_seconds + v_overlap_sec;

        IF v_session.is_active THEN
            v_is_clocked_in := TRUE;
            v_current_session_id := v_session.id;
        END IF;
    END LOOP;

    SELECT COALESCE(SUM(talk_secs), 0)
    INTO v_talk_seconds
    FROM public.calls
    WHERE caller_id = v_target_caller_id 
      AND (initiated_at AT TIME ZONE v_tz)::DATE = v_workday_date;

    v_progress_pct := ROUND(LEAST(100.0, (v_active_seconds::NUMERIC / v_target_seconds::NUMERIC) * 100), 1);

    RETURN json_build_object(
        'caller_id', v_target_caller_id,
        'date', v_workday_date,
        'timezone', v_tz,
        'active_seconds', v_active_seconds,
        'talk_seconds', v_talk_seconds,
        'target_seconds', v_target_seconds,
        'progress_pct', v_progress_pct,
        'quota_met', (v_active_seconds >= v_target_seconds),
        'is_clocked_in', v_is_clocked_in,
        'current_session_id', v_current_session_id
    );
END;
$$;

DROP POLICY IF EXISTS "team_messages_insert_own" ON public.team_messages;

CREATE POLICY "team_messages_insert_own"
ON public.team_messages FOR INSERT
TO authenticated
WITH CHECK (
    auth.uid() = sender_id 
    AND (is_announcement = FALSE OR public.is_owner())
);

CREATE OR REPLACE FUNCTION public.trg_sanitize_team_message()
RETURNS TRIGGER AS $$
DECLARE
    v_profile RECORD;
BEGIN
    SELECT full_name, role INTO v_profile
    FROM public.profiles
    WHERE id = auth.uid();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sender profile not found.';
    END IF;

    NEW.sender_id := auth.uid();
    NEW.sender_name := v_profile.full_name;
    NEW.sender_role := v_profile.role::text;

    IF NEW.is_announcement = TRUE AND v_profile.role != 'owner' THEN
        RAISE EXCEPTION 'Security violation: Only owners can broadcast team announcements.';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP TRIGGER IF EXISTS trg_team_messages_sanitize ON public.team_messages;
CREATE TRIGGER trg_team_messages_sanitize
    BEFORE INSERT ON public.team_messages
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_sanitize_team_message();

CREATE OR REPLACE FUNCTION public.submit_call_dialog(
    p_dial_attempt_id UUID,
    p_device_id UUID,
    p_number_e164 TEXT,
    p_call_type device_call_type,
    p_started_at TIMESTAMPTZ,
    p_duration_secs INT,
    p_sim_slot TEXT,
    p_clock_skew_secs INT,
    p_caller_claimed_connected BOOLEAN,
    p_outcome disposition_outcome,
    p_reason_ids UUID[],
    p_other_reason_text TEXT DEFAULT NULL,
    p_note TEXT DEFAULT NULL,
    p_seconds_after_call_end INT DEFAULT NULL,
    p_follow_up_due_at TIMESTAMPTZ DEFAULT NULL,
    p_follow_up_type follow_up_type DEFAULT NULL,
    p_evidence_source TEXT DEFAULT 'device_log'
)
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID;
    v_attempt RECORD;
    v_lead RECORD;
    v_min_talk_secs INT;
    v_is_hardware_verified BOOLEAN;
    v_dedupe_key TEXT;
    v_log_entry_id UUID := NULL;
    v_call_id UUID;
    v_disp_id UUID;
    v_new_lead_status lead_status;
    v_has_dnc_reason BOOLEAN := false;
    v_call_source call_source;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF p_device_id IS NULL THEN
        RAISE EXCEPTION 'Missing required device identifier.';
    END IF;

    SELECT * INTO v_attempt
    FROM public.dial_attempts
    WHERE id = p_dial_attempt_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Dial attempt not found.';
    END IF;

    IF v_attempt.caller_id != v_caller_id AND NOT public.is_owner() THEN
        RAISE EXCEPTION 'Security violation: Dial attempt does not belong to you.';
    END IF;

    IF v_attempt.status = 'closed' THEN
        SELECT id INTO v_call_id FROM public.calls 
        WHERE lead_id = v_attempt.lead_id AND caller_id = v_caller_id AND initiated_at = v_attempt.dialed_at
        LIMIT 1;

        RETURN jsonb_build_object(
            'success', true,
            'duplicate_submission', true,
            'message', 'Dial attempt already processed.',
            'call_id', v_call_id
        );
    END IF;

    SELECT * INTO v_lead
    FROM public.leads
    WHERE id = v_attempt.lead_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Associated lead not found.';
    END IF;

    IF p_number_e164 IS NOT NULL AND v_lead.phone_e164 IS NOT NULL THEN
        IF regexp_replace(p_number_e164, '\D', '', 'g') NOT LIKE '%' || right(regexp_replace(v_lead.phone_e164, '\D', '', 'g'), 10) THEN
            RAISE EXCEPTION 'Phone number mismatch: Submitted number does not match assigned lead.';
        END IF;
    END IF;

    IF p_duration_secs < 0 OR p_duration_secs > 86400 THEN
        RAISE EXCEPTION 'Invalid duration: Duration seconds must be between 0 and 86400.';
    END IF;

    IF p_started_at > (now() + interval '2 minutes') THEN
        RAISE EXCEPTION 'Invalid timestamp: Call start time cannot be in the future.';
    END IF;

    IF p_started_at < (v_attempt.dialed_at - interval '10 minutes') THEN
        RAISE EXCEPTION 'Invalid timestamp: Call start time precedes dial attempt.';
    END IF;

    SELECT COALESCE((value)::int, 10) INTO v_min_talk_secs
    FROM public.settings
    WHERE key = 'min_talk_seconds';
    IF v_min_talk_secs IS NULL THEN v_min_talk_secs := 10; END IF;

    v_is_hardware_verified := (p_evidence_source = 'device_log' AND p_sim_slot IS NOT NULL);

    IF v_is_hardware_verified THEN
        v_call_source := 'device_log';
    ELSE
        v_call_source := 'manual';
    END IF;

    IF p_duration_secs < v_min_talk_secs AND p_outcome = 'interested' THEN
        RAISE EXCEPTION 'Cannot claim interested on a call duration under the minimum % second threshold.', v_min_talk_secs;
    END IF;

    IF v_is_hardware_verified THEN
        v_dedupe_key := p_device_id::text || '_' || p_number_e164 || '_' || extract(epoch from p_started_at)::text || '_' || p_duration_secs::text;
        
        INSERT INTO public.device_call_log_entries (
            dial_attempt_id,
            device_id,
            number_e164,
            call_type,
            started_at,
            duration_secs,
            sim_slot,
            uploaded_at,
            clock_skew_secs,
            dedupe_key
        ) VALUES (
            p_dial_attempt_id,
            p_device_id,
            p_number_e164,
            p_call_type,
            p_started_at,
            p_duration_secs,
            p_sim_slot,
            timezone('utc'::text, now()),
            p_clock_skew_secs,
            v_dedupe_key
        )
        ON CONFLICT (dedupe_key) DO UPDATE SET
            dial_attempt_id = EXCLUDED.dial_attempt_id
        RETURNING id INTO v_log_entry_id;
    END IF;

    INSERT INTO public.calls (
        lead_id,
        caller_id,
        device_id,
        device_call_log_entry_id,
        source,
        status,
        initiated_at,
        ended_at,
        talk_secs
    ) VALUES (
        v_attempt.lead_id,
        v_caller_id,
        p_device_id,
        v_log_entry_id,
        v_call_source,
        'closed',
        v_attempt.dialed_at,
        p_started_at + (p_duration_secs * interval '1 second'),
        p_duration_secs
    )
    RETURNING id INTO v_call_id;

    INSERT INTO public.dispositions (
        call_id,
        lead_id,
        caller_id,
        connected,
        caller_claimed_connected,
        outcome,
        reason_ids,
        other_reason_text,
        note,
        submitted_at,
        seconds_after_call_end
    ) VALUES (
        v_call_id,
        v_attempt.lead_id,
        v_caller_id,
        (p_duration_secs >= v_min_talk_secs),
        p_caller_claimed_connected,
        p_outcome,
        p_reason_ids,
        p_other_reason_text,
        p_note,
        timezone('utc'::text, now()),
        p_seconds_after_call_end
    )
    RETURNING id INTO v_disp_id;

    SELECT EXISTS (
        SELECT 1 FROM public.reasons 
        WHERE id = ANY(p_reason_ids) AND label ILIKE '%not to be contacted%'
    ) INTO v_has_dnc_reason;

    IF v_has_dnc_reason THEN
        v_new_lead_status := 'do_not_call';
    ELSIF p_outcome = 'interested' THEN
        IF p_follow_up_due_at IS NOT NULL THEN
            v_new_lead_status := 'follow_up';
        ELSE
            v_new_lead_status := 'interested';
        END IF;
    ELSIF p_outcome = 'not_interested' THEN
        v_new_lead_status := 'not_interested';
    ELSE
        v_new_lead_status := 'called';
    END IF;

    UPDATE public.leads SET
        status = v_new_lead_status,
        attempt_count = attempt_count + 1,
        last_call_at = timezone('utc'::text, now()),
        next_follow_up_at = p_follow_up_due_at,
        updated_at = timezone('utc'::text, now())
    WHERE id = v_attempt.lead_id;

    IF p_outcome = 'interested' AND p_follow_up_due_at IS NOT NULL AND p_follow_up_type IS NOT NULL THEN
        INSERT INTO public.follow_ups (
            lead_id,
            assigned_to,
            due_at,
            type,
            status,
            source_disposition_id,
            notes
        ) VALUES (
            v_attempt.lead_id,
            v_caller_id,
            p_follow_up_due_at,
            p_follow_up_type,
            'open',
            v_disp_id,
            p_note
        );
    END IF;

    UPDATE public.dial_attempts SET
        status = 'closed',
        updated_at = timezone('utc'::text, now())
    WHERE id = p_dial_attempt_id;

    IF NOT v_is_hardware_verified THEN
        INSERT INTO public.flags (call_id, caller_id, dial_attempt_id, rule_code, severity, details)
        VALUES (
            v_call_id, 
            v_caller_id, 
            p_dial_attempt_id, 
            'MANUAL_UNVERIFIED_ENTRY', 
            'warn', 
            jsonb_build_object(
                'reason', 'No SIM call log matched; duration self-reported by caller',
                'manual_duration_secs', p_duration_secs,
                'evidence_source', p_evidence_source
            )
        );
    END IF;

    IF p_caller_claimed_connected AND p_duration_secs < v_min_talk_secs THEN
        INSERT INTO public.flags (call_id, caller_id, dial_attempt_id, rule_code, severity, details)
        VALUES (
            v_call_id, 
            v_caller_id, 
            p_dial_attempt_id, 
            'CLAIM_MISMATCH', 
            'high', 
            jsonb_build_object(
                'claimed', true, 
                'duration_secs', p_duration_secs, 
                'min_threshold', v_min_talk_secs
            )
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'call_id', v_call_id,
        'disposition_id', v_disp_id,
        'evidence_source', v_call_source,
        'is_verified', v_is_hardware_verified
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

REVOKE EXECUTE ON FUNCTION public.clock_in() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.clock_in() TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.clock_out(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.clock_out(UUID) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.get_daily_caller_quota(UUID, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_daily_caller_quota(UUID, DATE) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.submit_call_dialog(
    UUID, UUID, TEXT, device_call_type, TIMESTAMPTZ, INT, TEXT, INT, BOOLEAN, 
    disposition_outcome, UUID[], TEXT, TEXT, INT, TIMESTAMPTZ, follow_up_type, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_call_dialog(
    UUID, UUID, TEXT, device_call_type, TIMESTAMPTZ, INT, TEXT, INT, BOOLEAN, 
    disposition_outcome, UUID[], TEXT, TEXT, INT, TIMESTAMPTZ, follow_up_type, TEXT
) TO authenticated, service_role;

-- ============================================================================
-- 20261020000001_team_messages_admin_moderation.sql
-- Admin message moderation (Edit & Delete for Admin only)
-- Strictly restricts callers from editing or deleting team messages
-- ============================================================================

ALTER TABLE public.team_messages 
ADD COLUMN IF NOT EXISTS is_edited BOOLEAN NOT NULL DEFAULT FALSE;

ALTER TABLE public.team_messages 
ADD COLUMN IF NOT EXISTS edited_at TIMESTAMPTZ;

ALTER TABLE public.team_messages ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- Enhanced is_owner() recognizing service_role and owner profile
-- ============================================================================

-- SECURITY FIX (20261212000000_fix_is_owner.sql): the original definition here
-- tested `current_user IN ('postgres', ...)`, which is always true inside a
-- SECURITY DEFINER function, so every signed-in user passed is_owner(). This is
-- the corrected definition; see that migration for details.
CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS BOOLEAN AS $$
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
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP POLICY IF EXISTS "team_messages_delete_owner" ON public.team_messages;

CREATE POLICY "team_messages_delete_owner"
ON public.team_messages FOR DELETE
TO authenticated, service_role
USING (public.is_owner());

CREATE OR REPLACE FUNCTION public.trg_team_messages_delete_guard()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_owner() THEN
        RAISE EXCEPTION 'Access denied: Only owners/admins can delete team messages.';
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP TRIGGER IF EXISTS trg_team_messages_delete ON public.team_messages;
CREATE TRIGGER trg_team_messages_delete
    BEFORE DELETE ON public.team_messages
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_team_messages_delete_guard();

DROP POLICY IF EXISTS "team_messages_update_owner" ON public.team_messages;

CREATE POLICY "team_messages_update_owner"
ON public.team_messages FOR UPDATE
TO authenticated, service_role
USING (public.is_owner())
WITH CHECK (public.is_owner());

CREATE OR REPLACE FUNCTION public.trg_team_messages_update_guard()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT public.is_owner() THEN
        RAISE EXCEPTION 'Access denied: Only owners/admins can edit team messages.';
    END IF;

    NEW.id := OLD.id;
    NEW.sender_id := OLD.sender_id;
    NEW.sender_name := OLD.sender_name;
    NEW.sender_role := OLD.sender_role;
    NEW.created_at := OLD.created_at;

    NEW.is_edited := TRUE;
    NEW.edited_at := now();

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

DROP TRIGGER IF EXISTS trg_team_messages_update ON public.team_messages;
CREATE TRIGGER trg_team_messages_update
    BEFORE UPDATE ON public.team_messages
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_team_messages_update_guard();

CREATE OR REPLACE FUNCTION public.admin_edit_team_message(
    p_message_id UUID,
    p_new_content TEXT
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_is_owner BOOLEAN;
    v_updated RECORD;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Not authenticated.';
    END IF;

    SELECT (role = 'owner') INTO v_is_owner
    FROM public.profiles
    WHERE id = auth.uid();

    IF NOT COALESCE(v_is_owner, FALSE) THEN
        RAISE EXCEPTION 'Access denied: Only owners/admins can edit team messages.';
    END IF;

    IF p_new_content IS NULL OR trim(p_new_content) = '' THEN
        RAISE EXCEPTION 'Message content cannot be empty.';
    END IF;

    UPDATE public.team_messages
    SET 
        content = trim(p_new_content),
        is_edited = TRUE,
        edited_at = now()
    WHERE id = p_message_id
    RETURNING * INTO v_updated;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Message not found.';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'message_id', v_updated.id,
        'content', v_updated.content,
        'is_edited', v_updated.is_edited,
        'edited_at', v_updated.edited_at
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_edit_team_message(UUID, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_edit_team_message(UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_delete_team_message(
    p_message_id UUID
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
    v_is_owner BOOLEAN;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Not authenticated.';
    END IF;

    SELECT (role = 'owner') INTO v_is_owner
    FROM public.profiles
    WHERE id = auth.uid();

    IF NOT COALESCE(v_is_owner, FALSE) THEN
        RAISE EXCEPTION 'Access denied: Only owners/admins can delete team messages.';
    END IF;

    DELETE FROM public.team_messages
    WHERE id = p_message_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Message not found.';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'message_id', p_message_id
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_delete_team_message(UUID) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_team_message(UUID) TO authenticated;
-- 20261020000002_work_period_tracking_and_management.sql
-- Implements:
-- 1. Strict Work Period Enforcement: Callers cannot start dial attempts or submit calls unless clocked in.
-- 2. get_caller_work_status RPC: authoritative work status, active session, and duration for the caller.
-- 3. Leads and Callers Management: Ensures owners have authoritative RPCs and RLS for updating leads and caller profiles.

-- ============================================================================
-- 1. Enforce Active Work Period on start_dial_attempt
-- ============================================================================

CREATE OR REPLACE FUNCTION public.start_dial_attempt(
    p_lead_id UUID,
    p_device_id UUID DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID;
    v_lead RECORD;
    v_open_attempt_id UUID;
    v_new_attempt_id UUID;
    v_is_clocked_in BOOLEAN;
BEGIN
    v_caller_id := auth.uid();
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    -- 1. Strictly verify caller is clocked in (active work session)
    SELECT EXISTS (
        SELECT 1 FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = TRUE
    ) INTO v_is_clocked_in;

    IF NOT COALESCE(v_is_clocked_in, FALSE) THEN
        RAISE EXCEPTION 'NOT_CLOCKED_IN: Work login required. You must clock in to begin your work period before initiating calls.';
    END IF;

    -- 2. Verify lead exists and is assigned to caller (or caller is owner)
    SELECT * INTO v_lead FROM public.leads WHERE id = p_lead_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.';
    END IF;

    IF v_lead.status = 'do_not_call' THEN
        RAISE EXCEPTION 'LEAD_DNC: This lead is on the Do Not Call list.';
    END IF;

    IF NOT public.is_owner() AND v_lead.assigned_to IS DISTINCT FROM v_caller_id THEN
        RAISE EXCEPTION 'Access denied: You are not assigned to this lead.';
    END IF;

    -- 3. Check Call Lock (open dial attempt)
    SELECT id INTO v_open_attempt_id
    FROM public.dial_attempts
    WHERE caller_id = v_caller_id AND status = 'open'
    LIMIT 1;

    IF v_open_attempt_id IS NOT NULL THEN
        RAISE EXCEPTION 'CALL_LOCKED: You have an open dial attempt (%) awaiting completion.', v_open_attempt_id;
    END IF;

    -- 4. Create dial attempt
    INSERT INTO public.dial_attempts (
        lead_id,
        caller_id,
        device_id,
        dialed_at,
        status
    )
    VALUES (
        p_lead_id,
        v_caller_id,
        p_device_id,
        now(),
        'open'
    )
    RETURNING id INTO v_new_attempt_id;

    -- Increment attempt count
    UPDATE public.leads
    SET 
        attempt_count = COALESCE(attempt_count, 0) + 1,
        last_call_at = now(),
        status = CASE WHEN status = 'new' THEN 'in_progress' ELSE status END
    WHERE id = p_lead_id;

    RETURN jsonb_build_object(
        'success', true,
        'dial_attempt_id', v_new_attempt_id,
        'lead_id', p_lead_id,
        'dialed_at', now()
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

REVOKE EXECUTE ON FUNCTION public.start_dial_attempt(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_dial_attempt(UUID, UUID) TO authenticated, service_role;

-- ============================================================================
-- 2. RPC: get_caller_work_status
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_caller_work_status()
RETURNS JSONB AS $$
DECLARE
    v_caller_id UUID := auth.uid();
    v_session RECORD;
    v_tz TEXT;
    v_today DATE;
    v_today_seconds INT := 0;
BEGIN
    IF v_caller_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    v_tz := public.get_workday_timezone();
    v_today := (now() AT TIME ZONE v_tz)::DATE;

    -- Locate active session
    SELECT * INTO v_session
    FROM public.caller_work_sessions
    WHERE caller_id = v_caller_id AND is_active = TRUE
    ORDER BY started_at DESC
    LIMIT 1;

    -- Calculate total duration today
    SELECT COALESCE(SUM(
        CASE 
            WHEN is_active = TRUE THEN 
                COALESCE(duration_seconds, 0) + GREATEST(0, EXTRACT(EPOCH FROM (now() - started_at))::INT)
            ELSE 
                COALESCE(duration_seconds, 0)
        END
    ), 0)::INT INTO v_today_seconds
    FROM public.caller_work_sessions
    WHERE caller_id = v_caller_id AND session_date = v_today;

    RETURN jsonb_build_object(
        'is_clocked_in', (v_session.id IS NOT NULL),
        'current_session_id', v_session.id,
        'started_at', v_session.started_at,
        'active_seconds_today', v_today_seconds,
        'quota_target_seconds', 7200,
        'quota_met', (v_today_seconds >= 7200)
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp;

REVOKE EXECUTE ON FUNCTION public.get_caller_work_status() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_caller_work_status() TO authenticated, service_role;

-- ============================================================================
-- 3. Owner RPC: admin_update_lead
-- ============================================================================

CREATE OR REPLACE FUNCTION public.admin_update_lead(
    p_lead_id UUID,
    p_name TEXT DEFAULT NULL,
    p_phone_e164 TEXT DEFAULT NULL,
    p_company TEXT DEFAULT NULL,
    p_city TEXT DEFAULT NULL,
    p_status TEXT DEFAULT NULL,
    p_assigned_to UUID DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_next_follow_up_at TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_updated RECORD;
BEGIN
    IF NOT public.is_owner() THEN
        RAISE EXCEPTION 'Access denied: Only owners/admins can modify lead details.';
    END IF;

    UPDATE public.leads
    SET
        name = COALESCE(trim(p_name), name),
        phone_e164 = COALESCE(trim(p_phone_e164), phone_e164),
        company = CASE WHEN p_company IS NOT NULL THEN trim(p_company) ELSE company END,
        city = CASE WHEN p_city IS NOT NULL THEN trim(p_city) ELSE city END,
        status = COALESCE(p_status, status),
        assigned_to = CASE WHEN p_assigned_to IS NOT NULL THEN p_assigned_to ELSE assigned_to END,
        assigned_at = CASE WHEN p_assigned_to IS NOT NULL AND p_assigned_to IS DISTINCT FROM assigned_to THEN now() ELSE assigned_at END,
        notes = CASE WHEN p_notes IS NOT NULL THEN trim(p_notes) ELSE notes END,
        next_follow_up_at = p_next_follow_up_at,
        updated_at = now()
    WHERE id = p_lead_id
    RETURNING * INTO v_updated;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'lead', row_to_json(v_updated)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp;

REVOKE EXECUTE ON FUNCTION public.admin_update_lead FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_lead TO authenticated, service_role;


-- 20261212000001_caller_locations.sql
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


-- 20261212000002_admin_live_dashboard.sql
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


-- 20261212000003_call_recordings.sql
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


-- 20261212000004_live_location.sql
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


-- 20261212000005_recent_activity.sql
-- 20261212000005_recent_activity.sql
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


-- ============================================================================
-- Migration: 20261212000006_add_lead_city.sql
-- ============================================================================

-- Add the missing leads.city column. Every layer of the app (Flutter LeadModel,
-- web leads page, /api/leads route, caller page lead query, admin_update_lead RPC)
-- already expects it; no earlier migration created it.
ALTER TABLE public.leads ADD COLUMN IF NOT EXISTS city TEXT;


-- ============================================================================
-- Migration: 20261212000007_harden_security_definer.sql
-- ============================================================================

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

-- ============================================================================
-- Migration: 20261213000001_adhoc_work_call.sql
-- "Log any work call while on duty" — tracked ad-hoc call to a non-lead number.
-- ============================================================================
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

    SELECT EXISTS (
        SELECT 1 FROM public.caller_work_sessions
        WHERE caller_id = v_caller_id AND is_active = true
    ) INTO v_on_duty;

    IF NOT v_on_duty THEN
        RAISE EXCEPTION 'NOT_ON_DUTY: Clock in before logging a work call.';
    END IF;

    IF p_number_e164 IS NULL OR p_number_e164 !~ '^\+[1-9][0-9]{7,14}$' THEN
        RAISE EXCEPTION 'INVALID_NUMBER: Enter a valid phone number.';
    END IF;

    SELECT id INTO v_open_attempt_id
    FROM public.dial_attempts
    WHERE caller_id = v_caller_id AND status = 'open'
    LIMIT 1;

    IF v_open_attempt_id IS NOT NULL THEN
        RAISE EXCEPTION 'CALL_LOCKED: You have an open dial attempt (%) awaiting completion.', v_open_attempt_id;
    END IF;

    v_name := NULLIF(btrim(COALESCE(p_name, '')), '');

    SELECT id, status INTO v_lead_id, v_lead_status
    FROM public.leads
    WHERE phone_e164 = p_number_e164 AND assigned_to = v_caller_id
    ORDER BY created_at DESC
    LIMIT 1;

    IF v_lead_id IS NULL THEN
        INSERT INTO public.leads (
            phone_e164, name, assigned_to, assigned_at, status, notes
        ) VALUES (
            p_number_e164, v_name, v_caller_id, timezone('utc'::text, now()),
            'in_progress',
            'Ad-hoc work call (dialed by caller, not from an imported list)'
        )
        RETURNING id INTO v_lead_id;
    ELSE
        IF v_lead_status = 'do_not_call' THEN
            RAISE EXCEPTION 'Lead is marked as Do Not Call.';
        END IF;
        UPDATE public.leads
        SET status = 'in_progress', name = COALESCE(name, v_name),
            updated_at = timezone('utc'::text, now())
        WHERE id = v_lead_id;
    END IF;

    INSERT INTO public.dial_attempts (lead_id, caller_id, device_id, dialed_at, status)
    VALUES (v_lead_id, v_caller_id, p_device_id, timezone('utc'::text, now()), 'open')
    RETURNING id INTO v_new_attempt_id;

    RETURN jsonb_build_object(
        'success', true, 'dial_attempt_id', v_new_attempt_id,
        'lead_id', v_lead_id, 'phone_e164', p_number_e164
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';

REVOKE EXECUTE ON FUNCTION public.start_adhoc_dial_attempt(TEXT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_adhoc_dial_attempt(TEXT, UUID, TEXT) TO authenticated, service_role;
