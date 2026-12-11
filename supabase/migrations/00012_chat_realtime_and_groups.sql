-- ==============================================================================
-- 00012_chat_realtime_and_groups.sql
-- Private Chat Upgrades, Group Management, Presence, Typing, Reactions,
-- Receipts, Pinning, Forwarding, File/Voice Storage RLS & Realtime Publication
-- ==============================================================================

-- 1. Foreign Keys to public.profiles so PostgREST joins resolve cleanly
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_messages_sender_profile') THEN
        ALTER TABLE public.messages
            ADD CONSTRAINT fk_messages_sender_profile
            FOREIGN KEY (sender_id) REFERENCES public.profiles(id) ON DELETE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_conv_members_user_profile') THEN
        ALTER TABLE public.conversation_members
            ADD CONSTRAINT fk_conv_members_user_profile
            FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_conversations_creator_profile') THEN
        ALTER TABLE public.conversations
            ADD CONSTRAINT fk_conversations_creator_profile
            FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;
    END IF;
END $$;

-- 2. Extend Messages Table (files, video, forwarding, pinning)
ALTER TABLE public.messages DROP CONSTRAINT IF EXISTS messages_type_check;
ALTER TABLE public.messages
    ADD CONSTRAINT messages_type_check
    CHECK (type IN ('text', 'image', 'audio', 'video', 'file', 'system'));

ALTER TABLE public.messages
    ADD COLUMN IF NOT EXISTS attachment_name TEXT,
    ADD COLUMN IF NOT EXISTS forwarded_from_id UUID REFERENCES public.messages(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS pinned_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS pinned_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS metadata JSONB NOT NULL DEFAULT '{}'::jsonb;

CREATE INDEX IF NOT EXISTS idx_messages_pinned
    ON public.messages(conversation_id, pinned_at DESC)
    WHERE pinned_at IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_message_receipts_msg
    ON public.message_receipts(message_id);

-- 3. Message Reactions
CREATE TABLE IF NOT EXISTS public.message_reactions (
    message_id UUID NOT NULL REFERENCES public.messages(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    emoji TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (message_id, user_id, emoji)
);

CREATE INDEX IF NOT EXISTS idx_message_reactions_msg ON public.message_reactions(message_id);
ALTER TABLE public.message_reactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Reactions viewable by conversation members" ON public.message_reactions;
CREATE POLICY "Reactions viewable by conversation members"
    ON public.message_reactions FOR SELECT TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.messages m
            WHERE m.id = message_reactions.message_id
              AND public.is_conversation_member(m.conversation_id, auth.uid())
        )
    );

DROP POLICY IF EXISTS "Members can toggle own reactions" ON public.message_reactions;
CREATE POLICY "Members can toggle own reactions"
    ON public.message_reactions FOR INSERT TO authenticated
    WITH CHECK (
        user_id = auth.uid()
        AND EXISTS (
            SELECT 1 FROM public.messages m
            WHERE m.id = message_reactions.message_id
              AND public.is_conversation_member(m.conversation_id, auth.uid())
        )
    );

DROP POLICY IF EXISTS "Members can remove own reactions" ON public.message_reactions;
CREATE POLICY "Members can remove own reactions"
    ON public.message_reactions FOR DELETE TO authenticated
    USING (user_id = auth.uid());

-- 4. Real-Time User Presence (Heartbeat + Server-Side Expiration)
CREATE TABLE IF NOT EXISTS public.user_presence (
    user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'offline' CHECK (status IN ('online', 'away', 'offline')),
    last_heartbeat_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_user_presence_heartbeat ON public.user_presence(last_heartbeat_at DESC);
ALTER TABLE public.user_presence ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Presence viewable by authenticated users" ON public.user_presence;
CREATE POLICY "Presence viewable by authenticated users"
    ON public.user_presence FOR SELECT TO authenticated
    USING (TRUE);

DROP POLICY IF EXISTS "Users manage own presence" ON public.user_presence;
CREATE POLICY "Users manage own presence"
    ON public.user_presence FOR ALL TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- Heartbeat RPC updates user_presence and profiles.last_seen_at using server NOW()
CREATE OR REPLACE FUNCTION public.heartbeat_presence(p_status TEXT DEFAULT 'online')
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_status TEXT := CASE WHEN p_status IN ('online', 'away', 'offline') THEN p_status ELSE 'online' END;
BEGIN
    IF auth.uid() IS NULL THEN RETURN; END IF;

    INSERT INTO public.user_presence (user_id, status, last_heartbeat_at, updated_at)
    VALUES (auth.uid(), v_status, NOW(), NOW())
    ON CONFLICT (user_id) DO UPDATE SET
        status = EXCLUDED.status,
        last_heartbeat_at = NOW(),
        updated_at = NOW();

    UPDATE public.profiles
    SET last_seen_at = NOW()
    WHERE id = auth.uid();
END;
$$;

CREATE OR REPLACE FUNCTION public.set_user_offline()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN RETURN; END IF;

    INSERT INTO public.user_presence (user_id, status, last_heartbeat_at, updated_at)
    VALUES (auth.uid(), 'offline', NOW(), NOW())
    ON CONFLICT (user_id) DO UPDATE SET
        status = 'offline',
        updated_at = NOW();

    UPDATE public.profiles
    SET last_seen_at = NOW()
    WHERE id = auth.uid();
END;
$$;

-- Server-evaluated presence snapshot (considers user online only if heartbeat < 60s old)
CREATE OR REPLACE FUNCTION public.get_presence_snapshot()
RETURNS TABLE (
    user_id UUID,
    is_online BOOLEAN,
    status TEXT,
    last_seen_at TIMESTAMPTZ,
    show_last_seen BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT
        p.id AS user_id,
        (
            up.status = 'online'
            AND up.last_heartbeat_at > (NOW() - INTERVAL '60 seconds')
        ) AS is_online,
        CASE
            WHEN up.status = 'online' AND up.last_heartbeat_at > (NOW() - INTERVAL '60 seconds') THEN 'online'
            ELSE 'offline'
        END AS status,
        CASE WHEN p.show_last_seen THEN COALESCE(up.last_heartbeat_at, p.last_seen_at) ELSE NULL END AS last_seen_at,
        p.show_last_seen
    FROM public.profiles p
    LEFT JOIN public.user_presence up ON up.user_id = p.id
    WHERE p.is_banned = FALSE;
$$;

-- 5. Typing Indicators (Auto-expires in 6 seconds on read)
CREATE TABLE IF NOT EXISTS public.typing_indicators (
    conversation_id UUID NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (conversation_id, user_id)
);

ALTER TABLE public.typing_indicators ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Typing indicators viewable by conversation members" ON public.typing_indicators;
CREATE POLICY "Typing indicators viewable by conversation members"
    ON public.typing_indicators FOR SELECT TO authenticated
    USING (public.is_conversation_member(conversation_id, auth.uid()));

DROP POLICY IF EXISTS "Members can update own typing status" ON public.typing_indicators;
CREATE POLICY "Members can update own typing status"
    ON public.typing_indicators FOR ALL TO authenticated
    USING (user_id = auth.uid() AND public.is_conversation_member(conversation_id, auth.uid()))
    WITH CHECK (user_id = auth.uid() AND public.is_conversation_member(conversation_id, auth.uid()));

CREATE OR REPLACE FUNCTION public.set_typing_status(p_conv_id UUID, p_is_typing BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL THEN RETURN; END IF;
    IF NOT public.is_conversation_member(p_conv_id, auth.uid()) THEN RETURN; END IF;

    IF p_is_typing THEN
        INSERT INTO public.typing_indicators (conversation_id, user_id, updated_at)
        VALUES (p_conv_id, auth.uid(), NOW())
        ON CONFLICT (conversation_id, user_id) DO UPDATE SET updated_at = NOW();
    ELSE
        DELETE FROM public.typing_indicators
        WHERE conversation_id = p_conv_id AND user_id = auth.uid();
    END IF;
END;
$$;

-- 6. Group Invitations
CREATE TABLE IF NOT EXISTS public.group_invitations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    conversation_id UUID NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
    invited_user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    invited_by UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'declined')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    responded_at TIMESTAMPTZ,
    UNIQUE (conversation_id, invited_user_id)
);

ALTER TABLE public.group_invitations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Group invitations viewable by target or group admins" ON public.group_invitations;
CREATE POLICY "Group invitations viewable by target or group admins"
    ON public.group_invitations FOR SELECT TO authenticated
    USING (
        invited_user_id = auth.uid()
        OR invited_by = auth.uid()
        OR public.is_conversation_member(conversation_id, auth.uid())
    );

DROP POLICY IF EXISTS "Group admins can send invitations" ON public.group_invitations;
CREATE POLICY "Group admins can send invitations"
    ON public.group_invitations FOR INSERT TO authenticated
    WITH CHECK (
        invited_by = auth.uid()
        AND EXISTS (
            SELECT 1 FROM public.conversation_members cm
            WHERE cm.conversation_id = group_invitations.conversation_id
              AND cm.user_id = auth.uid()
              AND cm.role IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS "Invited users can respond to invitations" ON public.group_invitations;
CREATE POLICY "Invited users can respond to invitations"
    ON public.group_invitations FOR UPDATE TO authenticated
    USING (invited_user_id = auth.uid())
    WITH CHECK (invited_user_id = auth.uid());

-- 7. Group Policies & Announcement-Only Message Check
DROP POLICY IF EXISTS "Group owners and admins can update conversation" ON public.conversations;
CREATE POLICY "Group owners and admins can update conversation"
    ON public.conversations FOR UPDATE TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.conversation_members cm
            WHERE cm.conversation_id = conversations.id
              AND cm.user_id = auth.uid()
              AND cm.role IN ('owner', 'admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.conversation_members cm
            WHERE cm.conversation_id = conversations.id
              AND cm.user_id = auth.uid()
              AND cm.role IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS "Group owners can delete group" ON public.conversations;
CREATE POLICY "Group owners can delete group"
    ON public.conversations FOR DELETE TO authenticated
    USING (
        type IN ('group', 'community')
        AND (
            created_by = auth.uid()
            OR EXISTS (
                SELECT 1 FROM public.conversation_members cm
                WHERE cm.conversation_id = conversations.id
                  AND cm.user_id = auth.uid()
                  AND cm.role = 'owner'
            )
            OR public.has_permission('community.manage')
        )
    );

DROP POLICY IF EXISTS "Members can leave or admins can remove members" ON public.conversation_members;
CREATE POLICY "Members can leave or admins can remove members"
    ON public.conversation_members FOR DELETE TO authenticated
    USING (
        user_id = auth.uid()
        OR EXISTS (
            SELECT 1 FROM public.conversation_members cm
            WHERE cm.conversation_id = conversation_members.conversation_id
              AND cm.user_id = auth.uid()
              AND cm.role IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS "Group admins can update member roles" ON public.conversation_members;
CREATE POLICY "Group admins can update member roles"
    ON public.conversation_members FOR UPDATE TO authenticated
    USING (
        user_id = auth.uid()
        OR EXISTS (
            SELECT 1 FROM public.conversation_members cm
            WHERE cm.conversation_id = conversation_members.conversation_id
              AND cm.user_id = auth.uid()
              AND cm.role = 'owner'
        )
    );

-- Read receipts readable by fellow conversation members so senders see double blue ticks
DROP POLICY IF EXISTS "Users can manage own message receipts" ON public.message_receipts;
DROP POLICY IF EXISTS "Conversation members can view receipts" ON public.message_receipts;
CREATE POLICY "Conversation members can view receipts"
    ON public.message_receipts FOR SELECT TO authenticated
    USING (
        user_id = auth.uid()
        OR EXISTS (
            SELECT 1 FROM public.messages m
            WHERE m.id = message_receipts.message_id
              AND public.is_conversation_member(m.conversation_id, auth.uid())
        )
    );

DROP POLICY IF EXISTS "Users can insert own receipts" ON public.message_receipts;
CREATE POLICY "Users can insert own receipts"
    ON public.message_receipts FOR INSERT TO authenticated
    WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "Users can update own receipts" ON public.message_receipts;
CREATE POLICY "Users can update own receipts"
    ON public.message_receipts FOR UPDATE TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- 8. Enhanced Chat & Group Stored Procedures
CREATE OR REPLACE FUNCTION public.send_chat_message(
    conv_id UUID,
    msg_type TEXT,
    msg_body TEXT,
    media_url TEXT DEFAULT NULL,
    media_mime_type TEXT DEFAULT NULL,
    media_bytes BIGINT DEFAULT NULL,
    media_dur INTEGER DEFAULT NULL,
    reply_msg_id UUID DEFAULT NULL,
    p_attachment_name TEXT DEFAULT NULL,
    p_forwarded_from_id UUID DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    new_msg_id UUID;
    recent_count INTEGER;
    v_conv_type TEXT;
    v_announcement_only BOOLEAN;
    v_member_role TEXT;
BEGIN
    SELECT COUNT(*) INTO recent_count
    FROM public.messages
    WHERE sender_id = auth.uid()
      AND created_at > NOW() - INTERVAL '1 minute';

    IF recent_count >= 60 THEN
        RAISE EXCEPTION 'Rate limit reached. Please wait before sending more messages.';
    END IF;

    SELECT role INTO v_member_role
    FROM public.conversation_members
    WHERE conversation_id = conv_id AND user_id = auth.uid();

    IF v_member_role IS NULL THEN
        RAISE EXCEPTION 'You are not a member of this conversation.';
    END IF;

    SELECT type, is_announcement_only INTO v_conv_type, v_announcement_only
    FROM public.conversations
    WHERE id = conv_id;

    IF v_announcement_only = TRUE AND v_member_role NOT IN ('owner', 'admin') AND msg_type != 'system' THEN
        RAISE EXCEPTION 'Only group administrators can send messages in this announcement channel.';
    END IF;

    IF v_conv_type = 'direct' AND EXISTS (
        SELECT 1 FROM public.conversations c
        JOIN public.blocks b
          ON (b.blocker_id = c.direct_user1 AND b.blocked_id = c.direct_user2)
          OR (b.blocker_id = c.direct_user2 AND b.blocked_id = c.direct_user1)
        WHERE c.id = conv_id
    ) THEN
        RAISE EXCEPTION 'Cannot send messages because a user block is active.';
    END IF;

    INSERT INTO public.messages (
        conversation_id,
        sender_id,
        type,
        body,
        media_path,
        media_mime,
        media_size,
        media_duration_seconds,
        reply_to_id,
        attachment_name,
        forwarded_from_id
    ) VALUES (
        conv_id,
        auth.uid(),
        msg_type,
        msg_body,
        media_url,
        media_mime_type,
        media_bytes,
        media_dur,
        reply_msg_id,
        p_attachment_name,
        p_forwarded_from_id
    ) RETURNING id INTO new_msg_id;

    UPDATE public.conversations
    SET
        last_message_text = CASE
            WHEN msg_type = 'text' THEN left(msg_body, 80)
            WHEN msg_type = 'image' THEN '📷 Photo'
            WHEN msg_type = 'audio' THEN '🎤 Voice message'
            WHEN msg_type = 'video' THEN '🎬 Video'
            WHEN msg_type = 'file' THEN COALESCE('📎 ' || p_attachment_name, '📎 Document')
            WHEN msg_type = 'system' THEN left(msg_body, 80)
            ELSE 'Message'
        END,
        last_message_at = NOW()
    WHERE id = conv_id;

    -- Clear typing indicator immediately on send
    DELETE FROM public.typing_indicators
    WHERE conversation_id = conv_id AND user_id = auth.uid();

    RETURN new_msg_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_conversation_read(p_conv_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_last_msg_id UUID;
BEGIN
    IF auth.uid() IS NULL THEN RETURN; END IF;
    IF NOT public.is_conversation_member(p_conv_id, auth.uid()) THEN RETURN; END IF;

    SELECT id INTO v_last_msg_id
    FROM public.messages
    WHERE conversation_id = p_conv_id
    ORDER BY created_at DESC
    LIMIT 1;

    UPDATE public.conversation_members
    SET
        last_read_message_id = COALESCE(v_last_msg_id, last_read_message_id),
        last_read_at = NOW()
    WHERE conversation_id = p_conv_id AND user_id = auth.uid();

    INSERT INTO public.message_receipts (message_id, user_id, delivered_at, read_at)
    SELECT m.id, auth.uid(), NOW(), NOW()
    FROM public.messages m
    WHERE m.conversation_id = p_conv_id
      AND m.sender_id != auth.uid()
    ON CONFLICT (message_id, user_id) DO UPDATE SET
        read_at = COALESCE(public.message_receipts.read_at, NOW());
END;
$$;

CREATE OR REPLACE FUNCTION public.get_my_unread_counts()
RETURNS TABLE (
    conversation_id UUID,
    unread_count BIGINT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT
        cm.conversation_id,
        COUNT(m.id) AS unread_count
    FROM public.conversation_members cm
    LEFT JOIN public.messages m
      ON m.conversation_id = cm.conversation_id
     AND m.sender_id != auth.uid()
     AND m.created_at > COALESCE(cm.last_read_at, cm.joined_at, '1970-01-01'::timestamptz)
     AND NOT EXISTS (
         SELECT 1 FROM public.message_deletions md
         WHERE md.message_id = m.id AND md.user_id = auth.uid()
     )
    WHERE cm.user_id = auth.uid()
    GROUP BY cm.conversation_id;
$$;

CREATE OR REPLACE FUNCTION public.toggle_message_reaction(p_message_id UUID, p_emoji TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conv_id UUID;
    v_exists BOOLEAN;
BEGIN
    SELECT conversation_id INTO v_conv_id FROM public.messages WHERE id = p_message_id;
    IF v_conv_id IS NULL OR NOT public.is_conversation_member(v_conv_id, auth.uid()) THEN
        RAISE EXCEPTION 'Unauthorized to react to this message.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.message_reactions
        WHERE message_id = p_message_id AND user_id = auth.uid() AND emoji = p_emoji
    ) INTO v_exists;

    IF v_exists THEN
        DELETE FROM public.message_reactions
        WHERE message_id = p_message_id AND user_id = auth.uid() AND emoji = p_emoji;
    ELSE
        INSERT INTO public.message_reactions (message_id, user_id, emoji)
        VALUES (p_message_id, auth.uid(), p_emoji);
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.pin_chat_message(p_message_id UUID, p_pin BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conv_id UUID;
BEGIN
    SELECT conversation_id INTO v_conv_id FROM public.messages WHERE id = p_message_id;
    IF v_conv_id IS NULL OR NOT public.is_conversation_member(v_conv_id, auth.uid()) THEN
        RAISE EXCEPTION 'Unauthorized to pin this message.';
    END IF;

    UPDATE public.messages
    SET
        pinned_at = CASE WHEN p_pin THEN NOW() ELSE NULL END,
        pinned_by = CASE WHEN p_pin THEN auth.uid() ELSE NULL END
    WHERE id = p_message_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_group_conversation(
    p_title TEXT,
    p_member_ids UUID[],
    p_description TEXT DEFAULT NULL,
    p_avatar_url TEXT DEFAULT NULL,
    p_is_community BOOLEAN DEFAULT FALSE,
    p_is_announcement_only BOOLEAN DEFAULT FALSE
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_conv_id UUID;
    v_uid UUID;
    v_creator_name TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_is_community AND NOT public.has_permission('community.manage') THEN
        RAISE EXCEPTION 'Permission community.manage required to create community channels.';
    END IF;

    INSERT INTO public.conversations (
        type,
        title,
        description,
        avatar_url,
        created_by,
        is_announcement_only,
        is_open,
        last_message_text,
        last_message_at
    ) VALUES (
        CASE WHEN p_is_community THEN 'community' ELSE 'group' END,
        trim(p_title),
        p_description,
        p_avatar_url,
        auth.uid(),
        p_is_announcement_only,
        TRUE,
        'Group created',
        NOW()
    ) RETURNING id INTO v_conv_id;

    INSERT INTO public.conversation_members (conversation_id, user_id, role)
    VALUES (v_conv_id, auth.uid(), 'owner');

    IF p_member_ids IS NOT NULL THEN
        FOREACH v_uid IN ARRAY p_member_ids LOOP
            IF v_uid IS NOT NULL AND v_uid != auth.uid() THEN
                INSERT INTO public.conversation_members (conversation_id, user_id, role)
                VALUES (v_conv_id, v_uid, 'member')
                ON CONFLICT (conversation_id, user_id) DO NOTHING;
            END IF;
        END LOOP;
    END IF;

    SELECT display_name INTO v_creator_name FROM public.profiles WHERE id = auth.uid();

    INSERT INTO public.messages (conversation_id, sender_id, type, body)
    VALUES (
        v_conv_id,
        auth.uid(),
        'system',
        COALESCE(v_creator_name, 'A member') || ' created "' || trim(p_title) || '"'
    );

    RETURN v_conv_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.manage_group_member(
    p_conv_id UUID,
    p_target_user_id UUID,
    p_action TEXT,
    p_role TEXT DEFAULT 'member'
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_actor_role TEXT;
    v_target_role TEXT;
    v_target_name TEXT;
BEGIN
    SELECT role INTO v_actor_role
    FROM public.conversation_members
    WHERE conversation_id = p_conv_id AND user_id = auth.uid();

    IF v_actor_role IS NULL THEN
        RAISE EXCEPTION 'You are not a member of this group.';
    END IF;

    SELECT display_name INTO v_target_name FROM public.profiles WHERE id = p_target_user_id;

    IF p_action = 'leave' THEN
        DELETE FROM public.conversation_members
        WHERE conversation_id = p_conv_id AND user_id = auth.uid();
        INSERT INTO public.messages (conversation_id, sender_id, type, body)
        VALUES (p_conv_id, auth.uid(), 'system', COALESCE(v_target_name, 'Member') || ' left the group');
        RETURN;
    END IF;

    IF v_actor_role NOT IN ('owner', 'admin') THEN
        RAISE EXCEPTION 'Group admin privileges required.';
    END IF;

    IF p_action = 'add' THEN
        INSERT INTO public.conversation_members (conversation_id, user_id, role)
        VALUES (p_conv_id, p_target_user_id, 'member')
        ON CONFLICT (conversation_id, user_id) DO NOTHING;
        INSERT INTO public.messages (conversation_id, sender_id, type, body)
        VALUES (p_conv_id, auth.uid(), 'system', COALESCE(v_target_name, 'Member') || ' was added');
    ELSIF p_action = 'remove' THEN
        SELECT role INTO v_target_role
        FROM public.conversation_members
        WHERE conversation_id = p_conv_id AND user_id = p_target_user_id;
        IF v_target_role = 'owner' THEN
            RAISE EXCEPTION 'Cannot remove the group owner.';
        END IF;
        DELETE FROM public.conversation_members
        WHERE conversation_id = p_conv_id AND user_id = p_target_user_id;
        INSERT INTO public.messages (conversation_id, sender_id, type, body)
        VALUES (p_conv_id, auth.uid(), 'system', COALESCE(v_target_name, 'Member') || ' was removed');
    ELSIF p_action = 'set_role' THEN
        IF v_actor_role != 'owner' THEN
            RAISE EXCEPTION 'Only group owner can change admin roles.';
        END IF;
        IF p_role NOT IN ('member', 'admin') THEN
            RAISE EXCEPTION 'Invalid role.';
        END IF;
        UPDATE public.conversation_members
        SET role = p_role
        WHERE conversation_id = p_conv_id AND user_id = p_target_user_id;
    END IF;
END;
$$;

-- 9. Upgrade chat-media Bucket (25 MB, Images + Audio + Video + PDF + Office Docs) & Hardened RLS
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'chat-media',
    'chat-media',
    FALSE,
    26214400, -- 25 MB
    ARRAY[
        'image/jpeg', 'image/png', 'image/webp', 'image/gif',
        'audio/aac', 'audio/mp4', 'audio/m4a', 'audio/ogg', 'audio/x-m4a', 'audio/mpeg', 'audio/wav', 'audio/webm',
        'video/mp4', 'video/webm', 'video/quicktime',
        'application/pdf',
        'application/msword',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/vnd.ms-excel',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'application/vnd.ms-powerpoint',
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        'text/plain', 'text/csv', 'application/zip'
    ]
)
ON CONFLICT (id) DO UPDATE SET
    public = FALSE,
    file_size_limit = 26214400,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE OR REPLACE FUNCTION public.can_access_chat_media(object_name TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
STABLE
AS $$
DECLARE
    v_folder TEXT;
    v_conv_id UUID;
BEGIN
    IF auth.uid() IS NULL THEN RETURN FALSE; END IF;
    v_folder := (storage.foldername(object_name))[1];

    -- Group avatars folder: group-avatars/<conv_id>/...
    IF v_folder = 'group-avatars' THEN
        BEGIN
            v_conv_id := ((storage.foldername(object_name))[2])::UUID;
            RETURN public.is_conversation_member(v_conv_id, auth.uid());
        EXCEPTION WHEN OTHERS THEN
            RETURN FALSE;
        END;
    END IF;

    -- Conversation media folder: <conv_id>/<sender_id>/...
    BEGIN
        v_conv_id := v_folder::UUID;
        RETURN public.is_conversation_member(v_conv_id, auth.uid());
    EXCEPTION WHEN OTHERS THEN
        RETURN FALSE;
    END;
END;
$$;

DROP POLICY IF EXISTS "Chat media accessed by members" ON storage.objects;
CREATE POLICY "Chat media accessed by members"
    ON storage.objects FOR SELECT
    TO authenticated
    USING (
        bucket_id = 'chat-media'
        AND public.can_access_chat_media(name)
    );

DROP POLICY IF EXISTS "Chat media uploaded by authenticated users" ON storage.objects;
CREATE POLICY "Chat media uploaded by authenticated users"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (
        bucket_id = 'chat-media'
        AND public.can_access_chat_media(name)
    );

DROP POLICY IF EXISTS "Chat media deleted by members" ON storage.objects;
CREATE POLICY "Chat media deleted by members"
    ON storage.objects FOR DELETE
    TO authenticated
    USING (
        bucket_id = 'chat-media'
        AND (
            (storage.foldername(name))[2] = auth.uid()::text
            OR public.can_access_chat_media(name)
        )
    );

-- 10. Enable Supabase Realtime Publication on Chat & Presence Tables
DO $$
DECLARE
    t TEXT;
    tables_to_publish TEXT[] := ARRAY[
        'conversations',
        'conversation_members',
        'messages',
        'message_receipts',
        'message_reactions',
        'user_presence',
        'typing_indicators',
        'group_invitations'
    ];
BEGIN
    FOREACH t IN ARRAY tables_to_publish LOOP
        BEGIN
            EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
        EXCEPTION
            WHEN duplicate_object THEN NULL;
            WHEN undefined_object THEN NULL;
        END;
    END LOOP;
END $$;
