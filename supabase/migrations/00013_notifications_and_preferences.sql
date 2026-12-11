-- ==============================================================================
-- 00013_notifications_and_preferences.sql
-- Real-time In-App Notifications, Preferences, Deduplication & Triggers
-- ==============================================================================

-- 1. User Notification Preferences
CREATE TABLE IF NOT EXISTS public.user_preferences (
    user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    notify_private_messages BOOLEAN NOT NULL DEFAULT TRUE,
    notify_group_messages BOOLEAN NOT NULL DEFAULT TRUE,
    notify_calls BOOLEAN NOT NULL DEFAULT TRUE,
    notify_contact_online BOOLEAN NOT NULL DEFAULT FALSE,
    notify_group_activity BOOLEAN NOT NULL DEFAULT TRUE,
    push_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.user_preferences ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users manage own preferences" ON public.user_preferences;
CREATE POLICY "Users manage own preferences"
    ON public.user_preferences FOR ALL TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- 2. Notifications Table
CREATE TABLE IF NOT EXISTS public.notifications (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    type TEXT NOT NULL CHECK (type IN (
        'private_message',
        'group_message',
        'voice_call',
        'video_call',
        'group_call',
        'contact_online',
        'group_activity',
        'missed_call'
    )),
    title TEXT NOT NULL,
    body TEXT NOT NULL DEFAULT '',
    actor_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    conversation_id UUID REFERENCES public.conversations(id) ON DELETE CASCADE,
    reference_id TEXT,
    dedup_key TEXT,
    is_read BOOLEAN NOT NULL DEFAULT FALSE,
    read_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_notifications_user_created
    ON public.notifications(user_id, created_at DESC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_notifications_dedup
    ON public.notifications(user_id, dedup_key)
    WHERE dedup_key IS NOT NULL;

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users view own notifications" ON public.notifications;
CREATE POLICY "Users view own notifications"
    ON public.notifications FOR SELECT TO authenticated
    USING (user_id = auth.uid());

DROP POLICY IF EXISTS "Users update own notifications" ON public.notifications;
CREATE POLICY "Users update own notifications"
    ON public.notifications FOR UPDATE TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "Users delete own notifications" ON public.notifications;
CREATE POLICY "Users delete own notifications"
    ON public.notifications FOR DELETE TO authenticated
    USING (user_id = auth.uid());

-- 3. Stored Procedures to Mark Read / Ensure Preferences
CREATE OR REPLACE FUNCTION public.mark_notification_read(p_notification_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    UPDATE public.notifications
    SET is_read = TRUE, read_at = NOW()
    WHERE id = p_notification_id AND user_id = auth.uid();
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_all_notifications_read()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    UPDATE public.notifications
    SET is_read = TRUE, read_at = NOW()
    WHERE user_id = auth.uid() AND is_read = FALSE;
END;
$$;

-- 4. Automatic Notification Trigger on New Chat Messages
CREATE OR REPLACE FUNCTION public.handle_message_notification()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conv_type TEXT;
    v_conv_title TEXT;
    v_sender_name TEXT;
    v_member RECORD;
    v_notif_type TEXT;
    v_preview TEXT;
    v_should_notify BOOLEAN;
BEGIN
    SELECT type, title INTO v_conv_type, v_conv_title
    FROM public.conversations
    WHERE id = NEW.conversation_id;

    SELECT display_name INTO v_sender_name
    FROM public.profiles
    WHERE id = NEW.sender_id;

    IF NEW.type = 'system' THEN
        v_notif_type := 'group_activity';
    ELSIF v_conv_type = 'direct' THEN
        v_notif_type := 'private_message';
    ELSE
        v_notif_type := 'group_message';
    END IF;

    v_preview := CASE
        WHEN NEW.type = 'text' THEN left(NEW.body, 90)
        WHEN NEW.type = 'image' THEN 'Sent a photo'
        WHEN NEW.type = 'audio' THEN 'Sent a voice message'
        WHEN NEW.type = 'video' THEN 'Sent a video'
        WHEN NEW.type = 'file' THEN COALESCE('Shared ' || NEW.attachment_name, 'Shared a document')
        ELSE left(NEW.body, 90)
    END;

    FOR v_member IN
        SELECT cm.user_id, cm.muted_until
        FROM public.conversation_members cm
        WHERE cm.conversation_id = NEW.conversation_id
          AND cm.user_id != NEW.sender_id
    LOOP
        IF v_member.muted_until IS NOT NULL AND v_member.muted_until > NOW() THEN
            CONTINUE;
        END IF;

        SELECT
            CASE
                WHEN v_notif_type = 'private_message' THEN COALESCE(up.notify_private_messages, TRUE)
                WHEN v_notif_type = 'group_message' THEN COALESCE(up.notify_group_messages, TRUE)
                WHEN v_notif_type = 'group_activity' THEN COALESCE(up.notify_group_activity, TRUE)
                ELSE TRUE
            END
        INTO v_should_notify
        FROM public.user_preferences up
        WHERE up.user_id = v_member.user_id;

        IF COALESCE(v_should_notify, TRUE) THEN
            INSERT INTO public.notifications (
                user_id,
                type,
                title,
                body,
                actor_id,
                conversation_id,
                reference_id,
                dedup_key
            ) VALUES (
                v_member.user_id,
                v_notif_type,
                CASE
                    WHEN v_notif_type = 'private_message' THEN COALESCE(v_sender_name, 'New Message')
                    ELSE COALESCE(v_conv_title, 'Group') || ' • ' || COALESCE(v_sender_name, 'Member')
                END,
                v_preview,
                NEW.sender_id,
                NEW.conversation_id,
                NEW.id::TEXT,
                'msg:' || NEW.id::TEXT
            )
            ON CONFLICT (user_id, dedup_key) DO NOTHING;
        END IF;
    END LOOP;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_message_notification ON public.messages;
CREATE TRIGGER trg_message_notification
    AFTER INSERT ON public.messages
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_message_notification();

-- 5. Enable Realtime on Notifications & Preferences
DO $$
BEGIN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications;
EXCEPTION WHEN duplicate_object THEN NULL;
WHEN undefined_object THEN NULL;
END $$;
