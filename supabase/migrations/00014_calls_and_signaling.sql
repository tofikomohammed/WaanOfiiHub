-- ==============================================================================
-- 00014_calls_and_signaling.sql
-- Voice Calls, Video Calls & Group Calls (Sessions, Participants, Signaling)
-- ==============================================================================

-- 1. Call Sessions
CREATE TABLE IF NOT EXISTS public.call_sessions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    conversation_id UUID REFERENCES public.conversations(id) ON DELETE SET NULL,
    initiator_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    call_type TEXT NOT NULL CHECK (call_type IN ('voice', 'video', 'group')),
    title TEXT,
    status TEXT NOT NULL DEFAULT 'ringing' CHECK (status IN ('ringing', 'active', 'ended', 'missed', 'declined')),
    sfu_room_id TEXT,
    started_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    answered_at TIMESTAMPTZ,
    ended_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_call_sessions_initiator ON public.call_sessions(initiator_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_call_sessions_status ON public.call_sessions(status, started_at DESC);
ALTER TABLE public.call_sessions ENABLE ROW LEVEL SECURITY;

-- 2. Call Participants
CREATE TABLE IF NOT EXISTS public.call_participants (
    call_id UUID NOT NULL REFERENCES public.call_sessions(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    role TEXT NOT NULL DEFAULT 'participant' CHECK (role IN ('host', 'participant')),
    status TEXT NOT NULL DEFAULT 'invited' CHECK (status IN ('invited', 'ringing', 'joined', 'declined', 'left', 'missed')),
    is_muted BOOLEAN NOT NULL DEFAULT FALSE,
    is_camera_on BOOLEAN NOT NULL DEFAULT FALSE,
    joined_at TIMESTAMPTZ,
    left_at TIMESTAMPTZ,
    PRIMARY KEY (call_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_call_participants_user ON public.call_participants(user_id, status);
ALTER TABLE public.call_participants ENABLE ROW LEVEL SECURITY;

-- 3. WebRTC Signaling Messages (SDP Offer/Answer, ICE Candidates, State)
CREATE TABLE IF NOT EXISTS public.call_signals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    call_id UUID NOT NULL REFERENCES public.call_sessions(id) ON DELETE CASCADE,
    sender_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    recipient_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
    signal_type TEXT NOT NULL CHECK (signal_type IN ('offer', 'answer', 'ice', 'renegotiate', 'mute_state', 'end')),
    payload JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_call_signals_call ON public.call_signals(call_id, created_at ASC);
ALTER TABLE public.call_signals ENABLE ROW LEVEL SECURITY;

-- Helper to check call participation
CREATE OR REPLACE FUNCTION public.is_call_participant(_call_id UUID, _user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
STABLE
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.call_participants
        WHERE call_id = _call_id AND user_id = _user_id
    ) OR EXISTS (
        SELECT 1 FROM public.call_sessions
        WHERE id = _call_id AND initiator_id = _user_id
    );
$$;

-- RLS Policies
DROP POLICY IF EXISTS "Participants can view call sessions" ON public.call_sessions;
CREATE POLICY "Participants can view call sessions"
    ON public.call_sessions FOR SELECT TO authenticated
    USING (public.is_call_participant(id, auth.uid()));

DROP POLICY IF EXISTS "Authenticated users can initiate calls" ON public.call_sessions;
CREATE POLICY "Authenticated users can initiate calls"
    ON public.call_sessions FOR INSERT TO authenticated
    WITH CHECK (initiator_id = auth.uid());

DROP POLICY IF EXISTS "Participants can update call session" ON public.call_sessions;
CREATE POLICY "Participants can update call session"
    ON public.call_sessions FOR UPDATE TO authenticated
    USING (public.is_call_participant(id, auth.uid()));

DROP POLICY IF EXISTS "Participants view call members" ON public.call_participants;
CREATE POLICY "Participants view call members"
    ON public.call_participants FOR SELECT TO authenticated
    USING (public.is_call_participant(call_id, auth.uid()));

DROP POLICY IF EXISTS "Hosts can invite participants" ON public.call_participants;
CREATE POLICY "Hosts can invite participants"
    ON public.call_participants FOR INSERT TO authenticated
    WITH CHECK (public.is_call_participant(call_id, auth.uid()));

DROP POLICY IF EXISTS "Participants update own or host manages call" ON public.call_participants;
CREATE POLICY "Participants update own or host manages call"
    ON public.call_participants FOR UPDATE TO authenticated
    USING (
        user_id = auth.uid()
        OR EXISTS (
            SELECT 1 FROM public.call_sessions cs
            WHERE cs.id = call_participants.call_id AND cs.initiator_id = auth.uid()
        )
    );

DROP POLICY IF EXISTS "Participants view call signals" ON public.call_signals;
CREATE POLICY "Participants view call signals"
    ON public.call_signals FOR SELECT TO authenticated
    USING (
        public.is_call_participant(call_id, auth.uid())
        AND (recipient_id IS NULL OR recipient_id = auth.uid() OR sender_id = auth.uid())
    );

DROP POLICY IF EXISTS "Participants insert call signals" ON public.call_signals;
CREATE POLICY "Participants insert call signals"
    ON public.call_signals FOR INSERT TO authenticated
    WITH CHECK (
        sender_id = auth.uid()
        AND public.is_call_participant(call_id, auth.uid())
    );

-- 4. Call RPCs + Automatic Call & Missed-Call Notifications
CREATE OR REPLACE FUNCTION public.start_call_session(
    p_call_type TEXT,
    p_participant_ids UUID[],
    p_conversation_id UUID DEFAULT NULL,
    p_title TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_call_id UUID;
    v_uid UUID;
    v_caller_name TEXT;
    v_notif_type TEXT;
    v_should_notify BOOLEAN;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    INSERT INTO public.call_sessions (
        conversation_id,
        initiator_id,
        call_type,
        title,
        status,
        sfu_room_id
    ) VALUES (
        p_conversation_id,
        auth.uid(),
        p_call_type,
        p_title,
        'ringing',
        'woh-room-' || replace(gen_random_uuid()::TEXT, '-', '')
    ) RETURNING id INTO v_call_id;

    INSERT INTO public.call_participants (
        call_id, user_id, role, status, is_muted, is_camera_on, joined_at
    ) VALUES (
        v_call_id, auth.uid(), 'host', 'joined', FALSE, p_call_type IN ('video', 'group'), NOW()
    );

    SELECT display_name INTO v_caller_name FROM public.profiles WHERE id = auth.uid();

    v_notif_type := CASE
        WHEN p_call_type = 'voice' THEN 'voice_call'
        WHEN p_call_type = 'video' THEN 'video_call'
        ELSE 'group_call'
    END;

    IF p_participant_ids IS NOT NULL THEN
        FOREACH v_uid IN ARRAY p_participant_ids LOOP
            IF v_uid IS NOT NULL AND v_uid != auth.uid() THEN
                INSERT INTO public.call_participants (call_id, user_id, role, status)
                VALUES (v_call_id, v_uid, 'participant', 'ringing')
                ON CONFLICT (call_id, user_id) DO NOTHING;

                SELECT COALESCE(up.notify_calls, TRUE) INTO v_should_notify
                FROM public.user_preferences up
                WHERE up.user_id = v_uid;

                IF COALESCE(v_should_notify, TRUE) THEN
                    INSERT INTO public.notifications (
                        user_id, type, title, body, actor_id, conversation_id, reference_id, dedup_key
                    ) VALUES (
                        v_uid,
                        v_notif_type,
                        CASE
                            WHEN p_call_type = 'voice' THEN 'Incoming Voice Call'
                            WHEN p_call_type = 'video' THEN 'Incoming Video Call'
                            ELSE COALESCE(p_title, 'Group Call Invitation')
                        END,
                        COALESCE(v_caller_name, 'Someone') || ' is calling you',
                        auth.uid(),
                        p_conversation_id,
                        v_call_id::TEXT,
                        'call:' || v_call_id::TEXT
                    )
                    ON CONFLICT (user_id, dedup_key) DO NOTHING;
                END IF;
            END IF;
        END LOOP;
    END IF;

    RETURN v_call_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.respond_to_call(
    p_call_id UUID,
    p_accept BOOLEAN,
    p_with_camera BOOLEAN DEFAULT FALSE
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN RETURN; END IF;

    IF p_accept THEN
        UPDATE public.call_participants
        SET status = 'joined', joined_at = NOW(), is_camera_on = p_with_camera
        WHERE call_id = p_call_id AND user_id = auth.uid();

        UPDATE public.call_sessions
        SET status = 'active', answered_at = COALESCE(answered_at, NOW())
        WHERE id = p_call_id AND status = 'ringing';
    ELSE
        UPDATE public.call_participants
        SET status = 'declined', left_at = NOW()
        WHERE call_id = p_call_id AND user_id = auth.uid();

        IF NOT EXISTS (
            SELECT 1 FROM public.call_participants
            WHERE call_id = p_call_id AND user_id != auth.uid() AND status IN ('ringing', 'joined')
        ) THEN
            UPDATE public.call_sessions
            SET status = 'declined', ended_at = NOW()
            WHERE id = p_call_id AND status = 'ringing';
        END IF;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.end_call_session(
    p_call_id UUID,
    p_end_for_all BOOLEAN DEFAULT FALSE
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_initiator UUID;
    v_was_answered BOOLEAN;
    v_call_type TEXT;
    v_caller_name TEXT;
    v_missed RECORD;
BEGIN
    SELECT initiator_id, (answered_at IS NOT NULL), call_type
    INTO v_initiator, v_was_answered, v_call_type
    FROM public.call_sessions
    WHERE id = p_call_id;

    IF p_end_for_all OR v_initiator = auth.uid() OR v_call_type IN ('voice', 'video') THEN
        UPDATE public.call_participants
        SET
            status = CASE WHEN status IN ('ringing', 'invited') AND NOT v_was_answered THEN 'missed' ELSE 'left' END,
            left_at = COALESCE(left_at, NOW())
        WHERE call_id = p_call_id AND status IN ('ringing', 'invited', 'joined');

        UPDATE public.call_sessions
        SET
            status = CASE WHEN v_was_answered THEN 'ended' ELSE 'missed' END,
            ended_at = NOW()
        WHERE id = p_call_id;

        IF NOT v_was_answered THEN
            SELECT display_name INTO v_caller_name FROM public.profiles WHERE id = v_initiator;
            FOR v_missed IN
                SELECT user_id FROM public.call_participants
                WHERE call_id = p_call_id AND user_id != v_initiator AND status = 'missed'
            LOOP
                INSERT INTO public.notifications (
                    user_id, type, title, body, actor_id, reference_id, dedup_key
                ) VALUES (
                    v_missed.user_id,
                    'missed_call',
                    'Missed ' || initcap(v_call_type) || ' Call',
                    'Missed call from ' || COALESCE(v_caller_name, 'a contact'),
                    v_initiator,
                    p_call_id::TEXT,
                    'missed:' || p_call_id::TEXT
                )
                ON CONFLICT (user_id, dedup_key) DO NOTHING;
            END LOOP;
        END IF;
    ELSE
        UPDATE public.call_participants
        SET status = 'left', left_at = NOW()
        WHERE call_id = p_call_id AND user_id = auth.uid();
    END IF;
END;
$$;

-- Enable Realtime Publication
DO $$
DECLARE
    t TEXT;
    call_tables TEXT[] := ARRAY['call_sessions', 'call_participants', 'call_signals'];
BEGIN
    FOREACH t IN ARRAY call_tables LOOP
        BEGIN
            EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
        EXCEPTION WHEN duplicate_object THEN NULL;
        WHEN undefined_object THEN NULL;
        END;
    END LOOP;
END $$;
