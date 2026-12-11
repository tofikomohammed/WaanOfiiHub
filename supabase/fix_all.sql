-- ==============================================================================
-- WAAN-OFIIHUB: COMPLETE DATABASE & REALTIME REPAIR SCRIPT (fix_all.sql)
-- Run this in your Supabase SQL Editor (https://supabase.com/dashboard)
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- 1. Helper function with SECURITY DEFINER to eliminate infinite recursion in RLS
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_conversation_member(_conv_id UUID, _user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
STABLE
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.conversation_members
        WHERE conversation_id = _conv_id AND user_id = _user_id
    );
$$;

-- ------------------------------------------------------------------------------
-- 2. Fixed RLS Policies on Conversations
-- ------------------------------------------------------------------------------
ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Conversations viewable by members or if open community" ON public.conversations;
CREATE POLICY "Conversations viewable by members or if open community"
    ON public.conversations FOR SELECT TO authenticated
    USING (
        (type = 'community' AND is_open = TRUE)
        OR direct_user1 = auth.uid()
        OR direct_user2 = auth.uid()
        OR public.is_conversation_member(id, auth.uid())
    );

DROP POLICY IF EXISTS "Authenticated users can create conversations" ON public.conversations;
CREATE POLICY "Authenticated users can create conversations"
    ON public.conversations FOR INSERT TO authenticated
    WITH CHECK (created_by = auth.uid());

-- ------------------------------------------------------------------------------
-- 3. Fixed RLS Policies on Conversation Members (No recursion)
-- ------------------------------------------------------------------------------
ALTER TABLE public.conversation_members ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Members viewable by fellow members or open community" ON public.conversation_members;
CREATE POLICY "Members viewable by fellow members or open community"
    ON public.conversation_members FOR SELECT TO authenticated
    USING (
        user_id = auth.uid()
        OR public.is_conversation_member(conversation_id, auth.uid())
        OR EXISTS (
            SELECT 1 FROM public.conversations c
            WHERE c.id = conversation_members.conversation_id AND c.type = 'community' AND c.is_open = TRUE
        )
    );

DROP POLICY IF EXISTS "Conversation creators or members can add members" ON public.conversation_members;
CREATE POLICY "Conversation creators or members can add members"
    ON public.conversation_members FOR INSERT TO authenticated
    WITH CHECK (
        user_id = auth.uid()
        OR EXISTS (
            SELECT 1 FROM public.conversations c
            WHERE c.id = conversation_members.conversation_id AND c.created_by = auth.uid()
        )
        OR public.is_conversation_member(conversation_id, auth.uid())
    );

DROP POLICY IF EXISTS "Members can update their own member settings" ON public.conversation_members;
CREATE POLICY "Members can update their own member settings"
    ON public.conversation_members FOR UPDATE TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- ------------------------------------------------------------------------------
-- 4. Fixed RLS Policies on Messages
-- ------------------------------------------------------------------------------
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Messages readable only by conversation members" ON public.messages;
CREATE POLICY "Messages readable only by conversation members"
    ON public.messages FOR SELECT TO authenticated
    USING (
        public.is_conversation_member(conversation_id, auth.uid())
        AND NOT EXISTS (
            SELECT 1 FROM public.message_deletions md
            WHERE md.message_id = messages.id AND md.user_id = auth.uid()
        )
    );

DROP POLICY IF EXISTS "Send message requires membership and not blocked" ON public.messages;
CREATE POLICY "Send message requires membership and not blocked"
    ON public.messages FOR INSERT TO authenticated
    WITH CHECK (
        sender_id = auth.uid()
        AND public.is_conversation_member(conversation_id, auth.uid())
        AND NOT EXISTS (
            SELECT 1 FROM public.conversations c
            JOIN public.blocks b ON (b.blocker_id = c.direct_user1 AND b.blocked_id = auth.uid())
                                 OR (b.blocker_id = c.direct_user2 AND b.blocked_id = auth.uid())
            WHERE c.id = messages.conversation_id
        )
    );

-- ------------------------------------------------------------------------------
-- 5. Receipts & Deletions Policies
-- ------------------------------------------------------------------------------
ALTER TABLE public.message_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.message_deletions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can manage own message receipts" ON public.message_receipts;
CREATE POLICY "Users can manage own message receipts"
    ON public.message_receipts FOR ALL TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "Users can manage own message deletions" ON public.message_deletions;
CREATE POLICY "Users can manage own message deletions"
    ON public.message_deletions FOR ALL TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- ------------------------------------------------------------------------------
-- 6. Enable Realtime Broadcasting on messages & conversations
-- ------------------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables 
        WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'messages'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables 
        WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'conversations'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
    END IF;
END $$;

ALTER TABLE public.messages REPLICA IDENTITY FULL;
ALTER TABLE public.conversations REPLICA IDENTITY FULL;

-- ------------------------------------------------------------------------------
-- 7. Stored Procedures & Chat RPCs
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_direct_conversation(target_user_id UUID)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    u1 UUID;
    u2 UUID;
    existing_id UUID;
    new_id UUID;
BEGIN
    IF target_user_id = auth.uid() THEN
        RAISE EXCEPTION 'Cannot start conversation with yourself.';
    END IF;

    -- Check if either user has blocked the other
    IF EXISTS (
        SELECT 1 FROM public.blocks
        WHERE (blocker_id = auth.uid() AND blocked_id = target_user_id)
           OR (blocker_id = target_user_id AND blocked_id = auth.uid())
    ) THEN
        RAISE EXCEPTION 'Unable to start conversation due to user block.';
    END IF;

    -- Sort user IDs to enforce unique 1-to-1 constraint
    IF auth.uid() < target_user_id THEN
        u1 := auth.uid();
        u2 := target_user_id;
    ELSE
        u1 := target_user_id;
        u2 := auth.uid();
    END IF;

    -- Check existing
    SELECT id INTO existing_id
    FROM public.conversations
    WHERE direct_user1 = u1 AND direct_user2 = u2;

    IF existing_id IS NOT NULL THEN
        RETURN existing_id;
    END IF;

    -- Create new conversation
    INSERT INTO public.conversations (type, direct_user1, direct_user2, created_by)
    VALUES ('direct', u1, u2, auth.uid())
    RETURNING id INTO new_id;

    -- Add members
    INSERT INTO public.conversation_members (conversation_id, user_id, role)
    VALUES 
        (new_id, u1, 'member'),
        (new_id, u2, 'member')
    ON CONFLICT (conversation_id, user_id) DO NOTHING;

    RETURN new_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.send_chat_message(
    conv_id UUID,
    msg_type TEXT,
    msg_body TEXT,
    media_url TEXT DEFAULT NULL,
    media_mime_type TEXT DEFAULT NULL,
    media_bytes BIGINT DEFAULT NULL,
    media_dur INTEGER DEFAULT NULL,
    reply_msg_id UUID DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    new_msg_id UUID;
BEGIN
    -- Verify membership
    IF NOT EXISTS (
        SELECT 1 FROM public.conversation_members
        WHERE conversation_id = conv_id AND user_id = auth.uid()
    ) THEN
        RAISE EXCEPTION 'You are not a member of this conversation.';
    END IF;

    -- Insert message
    INSERT INTO public.messages (
        conversation_id,
        sender_id,
        type,
        body,
        media_path,
        media_mime,
        media_size,
        media_duration_seconds,
        reply_to_id
    ) VALUES (
        conv_id,
        auth.uid(),
        msg_type,
        msg_body,
        media_url,
        media_mime_type,
        media_bytes,
        media_dur,
        reply_msg_id
    ) RETURNING id INTO new_msg_id;

    -- Update conversation last message snippet
    UPDATE public.conversations
    SET 
        last_message_text = CASE 
            WHEN msg_type = 'text' THEN left(msg_body, 80)
            WHEN msg_type = 'image' THEN 'ðŸ“· Photo'
            WHEN msg_type = 'audio' THEN 'ðŸŽµ Voice note'
            ELSE 'Attachment'
        END,
        last_message_at = NOW()
    WHERE id = conv_id;

    RETURN new_msg_id;
END;
$$;

-- ------------------------------------------------------------------------------
-- 8. Contact Matching Function
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.match_contacts(hashes TEXT[])
RETURNS TABLE (
    id UUID,
    public_id TEXT,
    display_name TEXT,
    avatar_url TEXT,
    phone_verified BOOLEAN,
    phone_hash TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF array_length(hashes, 1) > 1000 THEN
        RAISE EXCEPTION 'Too many hashes provided in a single request (maximum 1000).';
    END IF;

    RETURN QUERY
    SELECT 
        p.id,
        p.public_id,
        p.display_name,
        p.avatar_url,
        p.phone_verified,
        p.phone_hash
    FROM public.profiles p
    WHERE 
        p.is_banned = FALSE
        AND p.allow_phone_discovery = TRUE
        AND p.phone_hash = ANY(hashes)
        AND p.id != auth.uid();
END;
$$;

-- ------------------------------------------------------------------------------
-- 9. Grant Permissions & Superadmin
-- ------------------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION public.is_conversation_member TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.start_direct_conversation TO authenticated;
GRANT EXECUTE ON FUNCTION public.send_chat_message TO authenticated;
GRANT EXECUTE ON FUNCTION public.match_contacts TO authenticated;

INSERT INTO public.user_roles (user_id, role_id)
SELECT u.id, r.id
FROM auth.users u
CROSS JOIN public.roles r
WHERE r.key = 'superadmin'
ON CONFLICT (user_id, role_id) DO NOTHING;


-- ------------------------------------------------------------------------------
-- 10. Blog Phase 1: Categories, Search, Hardened RLS & Storage Policies
-- ------------------------------------------------------------------------------
ALTER TABLE public.posts 
    ADD COLUMN IF NOT EXISTS category TEXT NOT NULL DEFAULT 'news'
    CHECK (category IN (
        'education',
        'technology',
        'health',
        'community',
        'agriculture',
        'business',
        'ethics',
        'news'
    ));

CREATE INDEX IF NOT EXISTS idx_posts_category_published 
    ON public.posts(category, published_at DESC) 
    WHERE status = 'published';

CREATE INDEX IF NOT EXISTS idx_posts_search_gin 
    ON public.posts USING gin(to_tsvector('english', title || ' ' || body));

DROP POLICY IF EXISTS "Published posts are readable by all authenticated" ON public.posts;
CREATE POLICY "Published posts are readable by all authenticated"
    ON public.posts FOR SELECT TO authenticated
    USING (
        status = 'published'
        OR author_id = auth.uid()
        OR public.has_permission('blog.edit_any')
    );

DROP POLICY IF EXISTS "Create post requires blog.create" ON public.posts;
CREATE POLICY "Create post requires blog.create"
    ON public.posts FOR INSERT TO authenticated
    WITH CHECK (
        author_id = auth.uid()
        AND public.has_permission('blog.create')
    );

DROP POLICY IF EXISTS "Edit post requires permissions" ON public.posts;
CREATE POLICY "Edit post requires permissions"
    ON public.posts FOR UPDATE TO authenticated
    USING (
        (author_id = auth.uid() AND public.has_permission('blog.edit_own'))
        OR public.has_permission('blog.edit_any')
    )
    WITH CHECK (
        (
            (author_id = auth.uid() AND public.has_permission('blog.edit_own'))
            AND (status != 'published' OR public.has_permission('blog.publish'))
        )
        OR public.has_permission('blog.edit_any')
    );

DROP POLICY IF EXISTS "Delete post requires blog.delete" ON public.posts;
DROP POLICY IF EXISTS "Delete post requires blog.delete or own draft" ON public.posts;
CREATE POLICY "Delete post requires blog.delete or own draft"
    ON public.posts FOR DELETE TO authenticated
    USING (
        (author_id = auth.uid() AND status = 'draft')
        OR public.has_permission('blog.delete')
    );

DROP POLICY IF EXISTS "Delete blog-media requires blog.delete" ON storage.objects;
DROP POLICY IF EXISTS "Delete blog-media requires blog.delete or own folder" ON storage.objects;
CREATE POLICY "Delete blog-media requires blog.delete or own folder"
    ON storage.objects FOR DELETE TO authenticated
    USING (
        bucket_id = 'blog-media'
        AND (
            (storage.foldername(name))[1] = auth.uid()::text
            OR public.has_permission('blog.delete')
        )
    );


-- ------------------------------------------------------------------------------
-- 11. Blog Phase B6: Media Storage, WAV Support & Enhanced Media RLS
-- ------------------------------------------------------------------------------
UPDATE storage.buckets
SET 
    allowed_mime_types = ARRAY[
        'image/jpeg', 
        'image/png', 
        'image/webp',
        'audio/mpeg', 
        'audio/mp4', 
        'audio/aac', 
        'audio/ogg', 
        'audio/x-m4a',
        'audio/wav',
        'audio/x-wav'
    ],
    file_size_limit = 26214400
WHERE id = 'blog-media';

CREATE OR REPLACE FUNCTION public.can_access_blog_media(object_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
STABLE
AS $$
    SELECT (
        public.has_permission('blog.edit_any')
        OR (storage.foldername(object_name))[1] = auth.uid()::text
        OR EXISTS (
            SELECT 1 FROM public.post_media pm
            JOIN public.posts p ON pm.post_id = p.id
            WHERE pm.storage_path = object_name
              AND p.status = 'published'
        )
        OR EXISTS (
            SELECT 1 FROM public.posts p
            WHERE (p.cover_url LIKE '%' || object_name OR p.cover_url = object_name)
              AND p.status = 'published'
        )
    );
$$;

DROP POLICY IF EXISTS "Published or author read blog-media" ON storage.objects;
CREATE POLICY "Published or author read blog-media"
    ON storage.objects FOR SELECT
    TO public
    USING (
        bucket_id = 'blog-media'
        AND public.can_access_blog_media(name)
    );

DROP POLICY IF EXISTS "Write blog-media requires blog.create" ON storage.objects;
CREATE POLICY "Write blog-media requires blog.create"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (
        bucket_id = 'blog-media'
        AND (
            (storage.foldername(name))[1] = auth.uid()::text
            OR public.has_permission('blog.edit_any')
        )
        AND public.has_permission('blog.create')
    );


-- ------------------------------------------------------------------------------
-- 10. Blog Discovery, Taxonomies, Filters, Sorting & Pagination (00009_blog_discovery.sql)
-- ------------------------------------------------------------------------------

-- Categories Table
CREATE TABLE IF NOT EXISTS public.blog_categories (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL UNIQUE,
    slug TEXT NOT NULL UNIQUE,
    description TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.blog_categories (name, slug, description)
VALUES
    ('Education', 'education', 'Educational articles, learning resources and knowledge sharing'),
    ('Technology & Innovation', 'technology', 'Tech insights, modern tools, digital literacy and software'),
    ('Health & Wellness', 'health', 'Human, plant and animal health, wellness and medicine'),
    ('Community Development', 'community', 'Community initiatives, social empowerment and local news'),
    ('Agriculture', 'agriculture', 'Farming techniques, agro-business, crops and livestock'),
    ('Business & Entrepreneurship', 'business', 'Startups, business strategy, finance and economics'),
    ('Ethics & Good Deeds', 'ethics', 'Morality, ethical leadership, spirituality and goodwill'),
    ('News & Updates', 'news', 'Official announcements, organizational updates and headlines')
ON CONFLICT (slug) DO UPDATE SET
    name = EXCLUDED.name,
    description = EXCLUDED.description;

-- Tags Table
CREATE TABLE IF NOT EXISTS public.blog_tags (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL UNIQUE,
    slug TEXT NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.blog_tags (name, slug)
VALUES
    ('Innovation', 'innovation'),
    ('Flutter', 'flutter'),
    ('Community', 'community'),
    ('Health', 'health'),
    ('Agriculture', 'agriculture'),
    ('Leadership', 'leadership'),
    ('Tips', 'tips'),
    ('Announcement', 'announcement')
ON CONFLICT (slug) DO NOTHING;

-- Add tags, likes_count, and comments_count
ALTER TABLE public.posts
    ADD COLUMN IF NOT EXISTS tags TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS likes_count INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS comments_count INTEGER NOT NULL DEFAULT 0;

-- Backfill counts
UPDATE public.posts p
SET 
    likes_count = (SELECT COUNT(*) FROM public.post_likes pl WHERE pl.post_id = p.id),
    comments_count = (SELECT COUNT(*) FROM public.post_comments pc WHERE pc.post_id = p.id AND pc.is_hidden = FALSE);

-- Likes trigger function
CREATE OR REPLACE FUNCTION public.handle_post_like_count()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    IF (TG_OP = 'INSERT') THEN
        UPDATE public.posts
        SET likes_count = likes_count + 1
        WHERE id = NEW.post_id;
        RETURN NEW;
    ELSIF (TG_OP = 'DELETE') THEN
        UPDATE public.posts
        SET likes_count = GREATEST(likes_count - 1, 0)
        WHERE id = OLD.post_id;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_post_likes_count ON public.post_likes;
CREATE TRIGGER trg_post_likes_count
    AFTER INSERT OR DELETE ON public.post_likes
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_post_like_count();

-- Comments trigger function
CREATE OR REPLACE FUNCTION public.handle_post_comment_count()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    IF (TG_OP = 'INSERT') THEN
        IF (NEW.is_hidden = FALSE) THEN
            UPDATE public.posts
            SET comments_count = comments_count + 1
            WHERE id = NEW.post_id;
        END IF;
        RETURN NEW;
    ELSIF (TG_OP = 'DELETE') THEN
        IF (OLD.is_hidden = FALSE) THEN
            UPDATE public.posts
            SET comments_count = GREATEST(comments_count - 1, 0)
            WHERE id = OLD.post_id;
        END IF;
        RETURN OLD;
    ELSIF (TG_OP = 'UPDATE') THEN
        IF (OLD.is_hidden = FALSE AND NEW.is_hidden = TRUE) THEN
            UPDATE public.posts
            SET comments_count = GREATEST(comments_count - 1, 0)
            WHERE id = NEW.post_id;
        ELSIF (OLD.is_hidden = TRUE AND NEW.is_hidden = FALSE) THEN
            UPDATE public.posts
            SET comments_count = comments_count + 1
            WHERE id = NEW.post_id;
        END IF;
        RETURN NEW;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_post_comments_count ON public.post_comments;
CREATE TRIGGER trg_post_comments_count
    AFTER INSERT OR DELETE OR UPDATE OF is_hidden ON public.post_comments
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_post_comment_count();

-- Indexes for Search, Filters, Sorting & Pagination
CREATE INDEX IF NOT EXISTS idx_posts_tags_gin ON public.posts USING gin(tags);
CREATE INDEX IF NOT EXISTS idx_posts_type_published ON public.posts(type) WHERE status = 'published';
CREATE INDEX IF NOT EXISTS idx_posts_published_date ON public.posts(published_at DESC) WHERE status = 'published';
CREATE INDEX IF NOT EXISTS idx_posts_likes_sort ON public.posts(likes_count DESC, published_at DESC) WHERE status = 'published';
CREATE INDEX IF NOT EXISTS idx_posts_comments_sort ON public.posts(comments_count DESC, published_at DESC) WHERE status = 'published';
CREATE INDEX IF NOT EXISTS idx_posts_full_search_gin ON public.posts USING gin(to_tsvector('english', title || ' ' || body || ' ' || array_to_string(tags, ' ')));

-- RLS
ALTER TABLE public.blog_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.blog_tags ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Categories readable by all" ON public.blog_categories;
CREATE POLICY "Categories readable by all"
    ON public.blog_categories FOR SELECT
    TO authenticated, anon
    USING (TRUE);

DROP POLICY IF EXISTS "Admin manage categories" ON public.blog_categories;
CREATE POLICY "Admin manage categories"
    ON public.blog_categories FOR ALL
    TO authenticated
    USING (public.has_permission('blog.edit_any'))
    WITH CHECK (public.has_permission('blog.edit_any'));

DROP POLICY IF EXISTS "Tags readable by all" ON public.blog_tags;
CREATE POLICY "Tags readable by all"
    ON public.blog_tags FOR SELECT
    TO authenticated, anon
    USING (TRUE);

DROP POLICY IF EXISTS "Create tags requires blog.create" ON public.blog_tags;
CREATE POLICY "Create tags requires blog.create"
    ON public.blog_tags FOR INSERT
    TO authenticated
    WITH CHECK (public.has_permission('blog.create'));

DROP POLICY IF EXISTS "Admin manage tags" ON public.blog_tags;
CREATE POLICY "Admin manage tags"
    ON public.blog_tags FOR UPDATE
    TO authenticated
    USING (public.has_permission('blog.edit_any'))
    WITH CHECK (public.has_permission('blog.edit_any'));

DROP POLICY IF EXISTS "Admin delete tags" ON public.blog_tags;
CREATE POLICY "Admin delete tags"
    ON public.blog_tags FOR DELETE
    TO authenticated
    USING (public.has_permission('blog.edit_any'));

DROP POLICY IF EXISTS "Published posts are readable by all authenticated" ON public.posts;
DROP POLICY IF EXISTS "Published posts readable publicly" ON public.posts;
CREATE POLICY "Published posts readable publicly"
    ON public.posts FOR SELECT
    TO authenticated, anon
    USING (
        status = 'published'
        OR (
            auth.uid() IS NOT NULL
            AND (author_id = auth.uid() OR public.has_permission('blog.edit_any'))
        )
    );

-- Stored Procedures for Category & Tag Management
CREATE OR REPLACE FUNCTION public.merge_blog_categories(p_source_slug TEXT, p_target_slug TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN
        RAISE EXCEPTION 'Access denied. blog.edit_any required.';
    END IF;
    IF p_source_slug = p_target_slug THEN
        RAISE EXCEPTION 'Source and target categories cannot be the same.';
    END IF;
    UPDATE public.posts SET category = p_target_slug, updated_at = NOW() WHERE category = p_source_slug;
    DELETE FROM public.blog_categories WHERE slug = p_source_slug;
END;
$$;

CREATE OR REPLACE FUNCTION public.delete_blog_category(p_slug_to_delete TEXT, p_fallback_slug TEXT DEFAULT 'news')
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN
        RAISE EXCEPTION 'Access denied. blog.edit_any required.';
    END IF;
    UPDATE public.posts SET category = p_fallback_slug, updated_at = NOW() WHERE category = p_slug_to_delete;
    DELETE FROM public.blog_categories WHERE slug = p_slug_to_delete;
END;
$$;

CREATE OR REPLACE FUNCTION public.merge_blog_tags(p_source_name TEXT, p_target_name TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
    src TEXT := lower(trim(p_source_name));
    tgt TEXT := lower(trim(p_target_name));
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN
        RAISE EXCEPTION 'Access denied. blog.edit_any required.';
    END IF;
    IF src = tgt THEN
        RAISE EXCEPTION 'Source and target tags cannot be identical.';
    END IF;
    UPDATE public.posts
    SET tags = ARRAY(SELECT DISTINCT t FROM unnest(array_replace(tags, src, tgt)) AS t),
        updated_at = NOW()
    WHERE src = ANY(tags);
    DELETE FROM public.blog_tags WHERE lower(name) = src OR slug = src;
END;
$$;

CREATE OR REPLACE FUNCTION public.delete_blog_tag(p_tag_name TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
    tag_cleaned TEXT := lower(trim(p_tag_name));
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN
        RAISE EXCEPTION 'Access denied. blog.edit_any required.';
    END IF;
    UPDATE public.posts
    SET tags = array_remove(tags, tag_cleaned), updated_at = NOW()
    WHERE tag_cleaned = ANY(tags);
    DELETE FROM public.blog_tags WHERE lower(name) = tag_cleaned OR slug = tag_cleaned;
END;
$$;


-- ------------------------------------------------------------------------------
-- 11. Blog QA Hardening, Bookmarks, Moderation & Abuse Rate Limits (00010_blog_qa_hardening.sql)
-- ------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.post_bookmarks (
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    post_id UUID NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, post_id)
);

CREATE INDEX IF NOT EXISTS idx_post_bookmarks_user ON public.post_bookmarks(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_post_bookmarks_post ON public.post_bookmarks(post_id);

ALTER TABLE public.post_bookmarks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own bookmarks" ON public.post_bookmarks;
CREATE POLICY "Users can view own bookmarks"
    ON public.post_bookmarks FOR SELECT
    TO authenticated
    USING (user_id = auth.uid());

DROP POLICY IF EXISTS "Users can add bookmarks" ON public.post_bookmarks;
CREATE POLICY "Users can add bookmarks"
    ON public.post_bookmarks FOR INSERT
    TO authenticated
    WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "Users can delete own bookmarks" ON public.post_bookmarks;
CREATE POLICY "Users can delete own bookmarks"
    ON public.post_bookmarks FOR DELETE
    TO authenticated
    USING (user_id = auth.uid());

-- Extend Reports Table
ALTER TABLE public.reports
    ADD COLUMN IF NOT EXISTS post_id UUID REFERENCES public.posts(id) ON DELETE CASCADE,
    ADD COLUMN IF NOT EXISTS comment_id UUID REFERENCES public.post_comments(id) ON DELETE CASCADE;

CREATE INDEX IF NOT EXISTS idx_reports_post ON public.reports(post_id);
CREATE INDEX IF NOT EXISTS idx_reports_comment ON public.reports(comment_id);

-- Enforce Author Immutability
CREATE OR REPLACE FUNCTION public.check_post_author_immutable()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    IF NEW.author_id <> OLD.author_id THEN
        RAISE EXCEPTION 'Security violation: author_id cannot be altered after creation.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_post_author_immutable ON public.posts;
CREATE TRIGGER trg_post_author_immutable
    BEFORE UPDATE ON public.posts
    FOR EACH ROW
    EXECUTE FUNCTION public.check_post_author_immutable();

-- Rate Limiting on Comments
CREATE OR REPLACE FUNCTION public.check_comment_rate_limit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
    last_comment_time TIMESTAMPTZ;
BEGIN
    SELECT created_at INTO last_comment_time
    FROM public.post_comments
    WHERE user_id = NEW.user_id
    ORDER BY created_at DESC
    LIMIT 1;

    IF last_comment_time IS NOT NULL AND (NOW() - last_comment_time) < INTERVAL '5 seconds' THEN
        RAISE EXCEPTION 'Rate limit exceeded: Please wait at least 5 seconds before posting another comment.';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_comment_rate_limit ON public.post_comments;
CREATE TRIGGER trg_check_comment_rate_limit
    BEFORE INSERT ON public.post_comments
    FOR EACH ROW
    EXECUTE FUNCTION public.check_comment_rate_limit();

-- Rate Limiting on Reports
CREATE OR REPLACE FUNCTION public.check_report_rate_limit()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
    recent_reports_count INTEGER;
BEGIN
    SELECT COUNT(*) INTO recent_reports_count
    FROM public.reports
    WHERE reporter_id = NEW.reporter_id
      AND created_at > (NOW() - INTERVAL '1 hour');

    IF recent_reports_count >= 10 THEN
        RAISE EXCEPTION 'Rate limit exceeded: Maximum 10 reports allowed per hour.';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_report_rate_limit ON public.reports;
CREATE TRIGGER trg_check_report_rate_limit
    BEFORE INSERT ON public.reports
    FOR EACH ROW
    EXECUTE FUNCTION public.check_report_rate_limit();


-- ------------------------------------------------------------------------------
-- 12. Blog Extras: Scheduling, Threaded Replies, Views & Moderation (00011_blog_extras.sql)
-- ------------------------------------------------------------------------------

ALTER TABLE public.posts DROP CONSTRAINT IF EXISTS posts_status_check;
ALTER TABLE public.posts ADD CONSTRAINT posts_status_check CHECK (status IN ('draft', 'published', 'archived', 'scheduled'));
ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS scheduled_for TIMESTAMPTZ, ADD COLUMN IF NOT EXISTS views_count INTEGER NOT NULL DEFAULT 0;

CREATE INDEX IF NOT EXISTS idx_posts_scheduled ON public.posts(scheduled_for ASC) WHERE status = 'scheduled';
CREATE INDEX IF NOT EXISTS idx_posts_views ON public.posts(views_count DESC);

CREATE OR REPLACE FUNCTION public.publish_due_scheduled_posts()
RETURNS INTEGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_updated INTEGER := 0;
BEGIN
    UPDATE public.posts
    SET status = 'published', published_at = NOW(), updated_at = NOW()
    WHERE status = 'scheduled' AND scheduled_for IS NOT NULL AND scheduled_for <= NOW();
    GET DIAGNOSTICS v_updated = ROW_COUNT;
    RETURN v_updated;
END;
$$;

ALTER TABLE public.post_comments ADD COLUMN IF NOT EXISTS parent_id UUID REFERENCES public.post_comments(id) ON DELETE CASCADE, ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();
CREATE INDEX IF NOT EXISTS idx_post_comments_parent ON public.post_comments(parent_id);

CREATE TABLE IF NOT EXISTS public.post_views (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    post_id UUID NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE,
    viewer_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    session_hash TEXT NOT NULL,
    viewed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_post_views_dedup ON public.post_views(post_id, session_hash, viewed_at DESC);
ALTER TABLE public.post_views ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Post views insertable" ON public.post_views;
CREATE POLICY "Post views insertable" ON public.post_views FOR INSERT TO authenticated, anon WITH CHECK (TRUE);

CREATE OR REPLACE FUNCTION public.record_post_view(p_post_id UUID, p_session_hash TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_author_id UUID; v_recent_view_exists BOOLEAN;
BEGIN
    SELECT author_id INTO v_author_id FROM public.posts WHERE id = p_post_id;
    IF v_author_id IS NULL THEN RETURN FALSE; END IF;
    IF auth.uid() IS NOT NULL AND auth.uid() = v_author_id THEN RETURN FALSE; END IF;
    SELECT EXISTS (
        SELECT 1 FROM public.post_views
        WHERE post_id = p_post_id AND (session_hash = p_session_hash OR (auth.uid() IS NOT NULL AND viewer_id = auth.uid()))
          AND viewed_at > (NOW() - INTERVAL '6 hours')
    ) INTO v_recent_view_exists;
    IF v_recent_view_exists THEN RETURN FALSE; END IF;
    INSERT INTO public.post_views (post_id, viewer_id, session_hash, viewed_at)
    VALUES (p_post_id, auth.uid(), p_session_hash, NOW());
    UPDATE public.posts SET views_count = views_count + 1 WHERE id = p_post_id;
    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_hide_comment(p_comment_id UUID, p_hide BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_post_id UUID;
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN RAISE EXCEPTION 'Access denied: requires blog.edit_any permission.'; END IF;
    SELECT post_id INTO v_post_id FROM public.post_comments WHERE id = p_comment_id;
    UPDATE public.post_comments SET is_hidden = p_hide WHERE id = p_comment_id;
    INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
    VALUES (auth.uid(), CASE WHEN p_hide THEN 'hide_comment' ELSE 'unhide_comment' END, 'post_comments', p_comment_id::TEXT, jsonb_build_object('post_id', v_post_id, 'is_hidden', p_hide));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_comment(p_comment_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_post_id UUID;
BEGIN
    IF NOT public.has_permission('blog.edit_any') THEN RAISE EXCEPTION 'Access denied: requires blog.edit_any permission.'; END IF;
    SELECT post_id INTO v_post_id FROM public.post_comments WHERE id = p_comment_id;
    DELETE FROM public.post_comments WHERE id = p_comment_id;
    INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
    VALUES (auth.uid(), 'delete_comment', 'post_comments', p_comment_id::TEXT, jsonb_build_object('post_id', v_post_id));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_post(p_post_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_title TEXT;
BEGIN
    IF NOT public.has_permission('blog.delete') THEN RAISE EXCEPTION 'Access denied: requires blog.delete permission.'; END IF;
    SELECT title INTO v_title FROM public.posts WHERE id = p_post_id;
    DELETE FROM public.posts WHERE id = p_post_id;
    INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
    VALUES (auth.uid(), 'delete_post', 'posts', p_post_id::TEXT, jsonb_build_object('title', v_title));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_set_publish_status(p_post_id UUID, p_publish BOOLEAN)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_title TEXT; v_new_status TEXT;
BEGIN
    IF NOT public.has_permission('blog.publish') THEN RAISE EXCEPTION 'Access denied: requires blog.publish permission.'; END IF;
    v_new_status := CASE WHEN p_publish THEN 'published' ELSE 'draft' END;
    UPDATE public.posts
    SET status = v_new_status, published_at = CASE WHEN p_publish THEN NOW() ELSE NULL END, updated_at = NOW()
    WHERE id = p_post_id RETURNING title INTO v_title;
    INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
    VALUES (auth.uid(), CASE WHEN p_publish THEN 'publish_post' ELSE 'unpublish_post' END, 'posts', p_post_id::TEXT, jsonb_build_object('title', v_title, 'status', v_new_status));
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_action_report(p_report_id UUID, p_action TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_post_id UUID; v_comment_id UUID;
BEGIN
    IF NOT public.has_permission('reports.review') THEN RAISE EXCEPTION 'Access denied: requires reports.review permission.'; END IF;
    SELECT post_id, comment_id INTO v_post_id, v_comment_id FROM public.reports WHERE id = p_report_id;
    IF p_action = 'dismiss' THEN
        UPDATE public.reports SET status = 'dismissed', reviewed_by = auth.uid() WHERE id = p_report_id;
    ELSIF p_action = 'action_hide' THEN
        IF v_comment_id IS NOT NULL THEN UPDATE public.post_comments SET is_hidden = TRUE WHERE id = v_comment_id; END IF;
        UPDATE public.reports SET status = 'actioned', reviewed_by = auth.uid() WHERE id = p_report_id;
    ELSIF p_action = 'action_delete' THEN
        IF v_comment_id IS NOT NULL THEN DELETE FROM public.post_comments WHERE id = v_comment_id;
        ELSIF v_post_id IS NOT NULL THEN DELETE FROM public.posts WHERE id = v_post_id; END IF;
        UPDATE public.reports SET status = 'actioned', reviewed_by = auth.uid() WHERE id = p_report_id;
    END IF;
    INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
    VALUES (auth.uid(), 'moderation_' || p_action, 'reports', p_report_id::TEXT, jsonb_build_object('action', p_action, 'post_id', v_post_id, 'comment_id', v_comment_id));
END;
$$;

-- ------------------------------------------------------------------------------
-- 15. Superadmin Elevation for tofiko@gmail.com & Schema Cache Reload
-- ------------------------------------------------------------------------------
DO $$
DECLARE
    target_user_id UUID;
    superadmin_role_id UUID;
    admin_role_id UUID;
BEGIN
    SELECT id INTO target_user_id FROM auth.users WHERE LOWER(email) = 'tofiko@gmail.com';
    SELECT id INTO superadmin_role_id FROM public.roles WHERE key = 'superadmin';
    SELECT id INTO admin_role_id FROM public.roles WHERE key = 'admin';

    IF target_user_id IS NOT NULL THEN
        IF superadmin_role_id IS NOT NULL THEN
            INSERT INTO public.user_roles (user_id, role_id, assigned_by)
            VALUES (target_user_id, superadmin_role_id, target_user_id)
            ON CONFLICT (user_id, role_id) DO NOTHING;
        END IF;

        IF admin_role_id IS NOT NULL THEN
            INSERT INTO public.user_roles (user_id, role_id, assigned_by)
            VALUES (target_user_id, admin_role_id, target_user_id)
            ON CONFLICT (user_id, role_id) DO NOTHING;
        END IF;

        INSERT INTO public.audit_logs (actor_id, action, target_type, target_id, metadata)
        VALUES (
            target_user_id,
            'bootstrap_superadmin',
            'user_roles',
            target_user_id::TEXT,
            jsonb_build_object('assigned_email', 'tofiko@gmail.com', 'roles', ARRAY['superadmin', 'admin'])
        );
        RAISE NOTICE 'Granted superadmin and admin to tofiko@gmail.com (%)', target_user_id;
    ELSE
        RAISE NOTICE 'User tofiko@gmail.com not yet registered in auth.users. Grant will take effect once registered.';
    END IF;
END $$;

-- Ensure relational integrity between posts/comments and profiles
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_posts_author_profile') THEN
        ALTER TABLE public.posts
            ADD CONSTRAINT fk_posts_author_profile
            FOREIGN KEY (author_id)
            REFERENCES public.profiles(id)
            ON DELETE CASCADE;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_post_comments_user_profile') THEN
        ALTER TABLE public.post_comments
            ADD CONSTRAINT fk_post_comments_user_profile
            FOREIGN KEY (user_id)
            REFERENCES public.profiles(id)
            ON DELETE CASCADE;
    END IF;
END $$;

-- Reload PostgREST schema cache to immediately resolve column caching issues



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
            WHEN msg_type = 'image' THEN 'ðŸ“· Photo'
            WHEN msg_type = 'audio' THEN 'ðŸŽ¤ Voice message'
            WHEN msg_type = 'video' THEN 'ðŸŽ¬ Video'
            WHEN msg_type = 'file' THEN COALESCE('ðŸ“Ž ' || p_attachment_name, 'ðŸ“Ž Document')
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
                    ELSE COALESCE(v_conv_title, 'Group') || ' â€¢ ' || COALESCE(v_sender_name, 'Member')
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

NOTIFY pgrst, 'reload schema';

