import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../models/chat_message.dart';
import '../models/conversation.dart';
import '../models/conversation_member.dart';
import 'chat_storage_service.dart';

class ChatRepository {
  final SupabaseClient? _client;
  final ChatStorageService _storage;

  ChatRepository(this._client, this._storage);

  String? get currentUserId => _client?.auth.currentUser?.id;

  Future<Map<String, Map<String, dynamic>>> _fetchProfilesByIds(
    Set<String> userIds,
  ) async {
    if (_client == null || userIds.isEmpty) return {};
    try {
      final rows = await _client
          .from('profiles')
          .select(
            'id, public_id, display_name, avatar_url, last_seen_at, show_last_seen',
          )
          .inFilter('id', userIds.toList());
      return {
        for (final row in (rows as List<dynamic>))
          (row as Map<String, dynamic>)['id'] as String: row,
      };
    } catch (_) {
      return {};
    }
  }

  Future<List<Conversation>> getConversations() async {
    if (_client == null || currentUserId == null) return [];

    final res = await _client
        .from('conversation_members')
        .select('role, muted_until, is_archived, conversation:conversations(*)')
        .eq('user_id', currentUserId!)
        .order('joined_at', ascending: false);

    final List<Map<String, dynamic>> convJsons = [];
    final otherUserIds = <String>{};

    for (final item in (res as List<dynamic>)) {
      final memberMap = item as Map<String, dynamic>;
      final convRaw = memberMap['conversation'] as Map<String, dynamic>?;
      if (convRaw == null) continue;
      final convJson = Map<String, dynamic>.from(convRaw);
      convJson['my_role'] = memberMap['role'] ?? 'member';
      convJson['muted_until'] = memberMap['muted_until'];
      convJson['is_archived'] = memberMap['is_archived'] ?? false;

      if (convJson['type'] == 'direct') {
        final u1 = convJson['direct_user1'] as String?;
        final u2 = convJson['direct_user2'] as String?;
        final otherId = (u1 == currentUserId) ? u2 : u1;
        if (otherId != null && otherId.isNotEmpty) {
          otherUserIds.add(otherId);
        }
      }
      convJsons.add(convJson);
    }

    final profilesMap = await _fetchProfilesByIds(otherUserIds);

    final unreadMap = <String, int>{};
    try {
      final countsRes = await _client.rpc('get_my_unread_counts');
      for (final row in (countsRes as List<dynamic>)) {
        final map = row as Map<String, dynamic>;
        unreadMap[map['conversation_id'] as String] =
            (map['unread_count'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {}

    final list = <Conversation>[];
    for (final convJson in convJsons) {
      if (convJson['type'] == 'direct') {
        final u1 = convJson['direct_user1'] as String?;
        final u2 = convJson['direct_user2'] as String?;
        final otherId = (u1 == currentUserId) ? u2 : u1;
        if (otherId != null && profilesMap.containsKey(otherId)) {
          convJson['other_user'] = profilesMap[otherId];
        }
      }
      final id = convJson['id'] as String;
      if (unreadMap.containsKey(id)) {
        convJson['unread_count'] = unreadMap[id];
      }
      list.add(Conversation.fromJson(convJson, currentUserId: currentUserId));
    }

    list.sort((a, b) {
      final aTime = a.lastMessageAt ?? a.createdAt;
      final bTime = b.lastMessageAt ?? b.createdAt;
      return bTime.compareTo(aTime);
    });
    return list;
  }

  /// Watches conversations list in real time via Postgres changes.
  Stream<List<Conversation>> watchConversations() async* {
    if (_client == null || currentUserId == null) {
      yield [];
      return;
    }

    try {
      yield await getConversations();
    } catch (_) {
      yield [];
    }

    final controller = StreamController<List<Conversation>>();
    RealtimeChannel? channel;

    Future<void> emitFresh() async {
      if (controller.isClosed) return;
      try {
        controller.add(await getConversations());
      } catch (_) {}
    }

    try {
      channel = _client
          .channel('convs_watcher:$currentUserId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'conversations',
            callback: (_) => unawaited(emitFresh()),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'conversation_members',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: currentUserId!,
            ),
            callback: (_) => unawaited(emitFresh()),
          )
          .subscribe();

      yield* controller.stream;
    } finally {
      if (channel != null) {
        unawaited(_client.removeChannel(channel));
      }
      await controller.close();
    }
  }

  Future<Conversation?> getConversation(String conversationId) async {
    if (_client == null || currentUserId == null) return null;
    try {
      final res = await _client
          .from('conversations')
          .select('*')
          .eq('id', conversationId)
          .maybeSingle();
      if (res == null) return null;
      final convJson = Map<String, dynamic>.from(res);

      try {
        final myMember = await _client
            .from('conversation_members')
            .select('role, muted_until, is_archived')
            .eq('conversation_id', conversationId)
            .eq('user_id', currentUserId!)
            .maybeSingle();
        if (myMember != null) {
          convJson['my_role'] = myMember['role'];
          convJson['muted_until'] = myMember['muted_until'];
          convJson['is_archived'] = myMember['is_archived'];
        }
      } catch (_) {}

      if (convJson['type'] == 'direct') {
        final u1 = convJson['direct_user1'] as String?;
        final u2 = convJson['direct_user2'] as String?;
        final otherId = (u1 == currentUserId) ? u2 : u1;
        if (otherId != null) {
          final profiles = await _fetchProfilesByIds({otherId});
          if (profiles.containsKey(otherId)) {
            convJson['other_user'] = profiles[otherId];
          }
        }
      }
      return Conversation.fromJson(convJson, currentUserId: currentUserId);
    } catch (_) {
      return null;
    }
  }

  Future<String?> startDirectChat(String targetUserId) async {
    if (_client == null) return null;
    final res = await _client.rpc(
      'start_direct_conversation',
      params: {'target_user_id': targetUserId},
    );
    return res as String?;
  }

  Future<List<ChatMessage>> _enrichMessages(
    List<Map<String, dynamic>> rawList,
  ) async {
    if (_client == null || rawList.isEmpty) return [];
    final senderIds = rawList
        .map((m) => m['sender_id'] as String?)
        .whereType<String>()
        .toSet();
    final msgIds = rawList.map((m) => m['id'] as String).toList();

    final profilesMap = await _fetchProfilesByIds(senderIds);

    final reactionsByMsg = <String, List<Map<String, dynamic>>>{};
    final receiptsByMsg = <String, List<Map<String, dynamic>>>{};

    try {
      final reactionsRes = await _client
          .from('message_reactions')
          .select('*')
          .inFilter('message_id', msgIds);
      for (final r in (reactionsRes as List<dynamic>)) {
        final map = r as Map<String, dynamic>;
        final mid = map['message_id'] as String;
        reactionsByMsg.putIfAbsent(mid, () => []).add(map);
      }
    } catch (_) {}

    try {
      final receiptsRes = await _client
          .from('message_receipts')
          .select('*')
          .inFilter('message_id', msgIds);
      for (final r in (receiptsRes as List<dynamic>)) {
        final map = r as Map<String, dynamic>;
        final mid = map['message_id'] as String;
        receiptsByMsg.putIfAbsent(mid, () => []).add(map);
      }
    } catch (_) {}

    final byId = {for (final m in rawList) m['id'] as String: m};

    final enriched = <ChatMessage>[];
    for (final raw in rawList) {
      final item = Map<String, dynamic>.from(raw);
      final sid = item['sender_id'] as String?;
      if (sid != null && profilesMap.containsKey(sid)) {
        item['profiles'] = profilesMap[sid];
      }
      final mid = item['id'] as String;
      item['message_reactions'] = reactionsByMsg[mid] ?? const [];
      item['message_receipts'] = receiptsByMsg[mid] ?? const [];

      final replyToId = item['reply_to_id'] as String?;
      if (replyToId != null && byId.containsKey(replyToId)) {
        final replied = byId[replyToId]!;
        final repliedSid = replied['sender_id'] as String?;
        item['reply_sender_name'] = profilesMap[repliedSid]?['display_name'];
        item['reply_preview_text'] = replied['body'] as String?;
      }
      enriched.add(ChatMessage.fromJson(item, currentUserId: currentUserId));
    }

    return enriched;
  }

  Future<List<ChatMessage>> getMessages(
    String conversationId, {
    int limit = 60,
    DateTime? before,
    String? searchQuery,
  }) async {
    if (_client == null) return [];

    var query = _client
        .from('messages')
        .select('*')
        .eq('conversation_id', conversationId);

    if (before != null) {
      query = query.lt('created_at', before.toUtc().toIso8601String());
    }
    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      query = query.ilike('body', '%${searchQuery.trim()}%');
    }

    final res = await query.order('created_at', ascending: false).limit(limit);

    final rawList = List<Map<String, dynamic>>.from(res as List<dynamic>)
      ..sort(
        (a, b) =>
            DateTime.parse(a['created_at'] as String)
                .compareTo(DateTime.parse(b['created_at'] as String)),
      );

    return _enrichMessages(rawList);
  }

  Stream<List<ChatMessage>> streamMessages(String conversationId) async* {
    if (_client == null) {
      yield [];
      return;
    }

    try {
      yield await getMessages(conversationId);
    } catch (_) {
      yield [];
    }

    final controller = StreamController<List<ChatMessage>>();
    RealtimeChannel? channel;
    Timer? pollTimer;
    bool realtimeHealthy = false;

    Future<void> emitFresh() async {
      if (controller.isClosed) return;
      try {
        final fresh = await getMessages(conversationId);
        if (!controller.isClosed) {
          controller.add(fresh);
        }
      } catch (_) {}
    }

    try {
      channel = _client
          .channel('chat_room:$conversationId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'messages',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'conversation_id',
              value: conversationId,
            ),
            callback: (_) {
              realtimeHealthy = true;
              unawaited(emitFresh());
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'message_reactions',
            callback: (_) => unawaited(emitFresh()),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'message_receipts',
            callback: (_) => unawaited(emitFresh()),
          )
          .subscribe((status, [err]) {
            if (status == RealtimeSubscribeStatus.subscribed) {
              realtimeHealthy = true;
            }
          });

      // Fallback lightweight refresh every 6s only if realtime subscription isn't active
      pollTimer = Timer.periodic(const Duration(seconds: 6), (_) {
        if (!realtimeHealthy && !controller.isClosed) {
          unawaited(emitFresh());
        }
      });

      yield* controller.stream;
    } finally {
      pollTimer?.cancel();
      if (channel != null) {
        unawaited(_client.removeChannel(channel));
      }
      await controller.close();
    }
  }

  Future<void> markConversationRead(String conversationId) async {
    if (_client == null || currentUserId == null) return;
    try {
      await _client.rpc(
        'mark_conversation_read',
        params: {'p_conv_id': conversationId},
      );
    } catch (_) {}
  }

  Future<void> sendMessage({
    required String conversationId,
    required String body,
    String type = 'text',
    String? mediaUrl,
    String? mediaMime,
    int? mediaBytes,
    int? durationSeconds,
    String? replyToId,
    String? attachmentName,
    String? forwardedFromId,
  }) async {
    if (_client == null) return;
    final params = <String, dynamic>{
      'conv_id': conversationId,
      'msg_type': type,
      'msg_body': body,
      'media_url': mediaUrl,
      'media_mime_type': mediaMime,
      'media_bytes': mediaBytes,
      'media_dur': durationSeconds,
      'reply_msg_id': replyToId,
    };
    if (attachmentName != null) {
      params['p_attachment_name'] = attachmentName;
    }
    if (forwardedFromId != null) {
      params['p_forwarded_from_id'] = forwardedFromId;
    }

    await _client.rpc('send_chat_message', params: params);
  }

  Future<void> editMessage(String messageId, String newBody) async {
    if (_client == null) return;
    await _client.rpc(
      'edit_chat_message',
      params: {'msg_id': messageId, 'new_text': newBody.trim()},
    );
  }

  Future<void> deleteMessageForEveryone(String messageId) async {
    if (_client == null) return;
    await _client.rpc(
      'delete_chat_message_for_everyone',
      params: {'msg_id': messageId},
    );
  }

  Future<void> deleteMessageForMe(String messageId) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('message_deletions').upsert({
      'message_id': messageId,
      'user_id': currentUserId,
    });
  }

  Future<void> toggleReaction(String messageId, String emoji) async {
    if (_client == null || currentUserId == null) return;
    await _client.rpc(
      'toggle_message_reaction',
      params: {'p_message_id': messageId, 'p_emoji': emoji},
    );
  }

  Future<void> pinMessage(String messageId, bool pin) async {
    if (_client == null) return;
    await _client.rpc(
      'pin_chat_message',
      params: {'p_message_id': messageId, 'p_pin': pin},
    );
  }

  Future<void> forwardMessage(ChatMessage msg, String targetConvId) async {
    await sendMessage(
      conversationId: targetConvId,
      body: msg.body,
      type: msg.type,
      mediaUrl: msg.mediaPath,
      mediaMime: msg.mediaMime,
      mediaBytes: msg.mediaSize,
      durationSeconds: msg.mediaDurationSeconds,
      attachmentName: msg.attachmentName,
      forwardedFromId: msg.id,
    );
  }

  Future<List<ChatMessage>> getSharedMedia(String conversationId) async {
    if (_client == null) return [];
    final res = await _client
        .from('messages')
        .select('*')
        .eq('conversation_id', conversationId)
        .inFilter('type', ['image', 'audio', 'video', 'file'])
        .eq('deleted_for_everyone', false)
        .order('created_at', ascending: false)
        .limit(60);

    return _enrichMessages(List<Map<String, dynamic>>.from(res as List));
  }

  Future<String?> createGroup({
    required String title,
    required List<String> memberIds,
    String? description,
    XFile? avatarFile,
    bool isCommunity = false,
    bool isAnnouncementOnly = false,
  }) async {
    if (_client == null || currentUserId == null) return null;

    final convId = await _client.rpc(
      'create_group_conversation',
      params: {
        'p_title': title,
        'p_member_ids': memberIds,
        'p_description': description,
        'p_avatar_url': null,
        'p_is_community': isCommunity,
        'p_is_announcement_only': isAnnouncementOnly,
      },
    ) as String?;

    if (convId != null && avatarFile != null) {
      final url = await _storage.uploadGroupAvatar(
        conversationId: convId,
        file: avatarFile,
      );
      await _client
          .from('conversations')
          .update({'avatar_url': url})
          .eq('id', convId);
    }
    return convId;
  }

  Future<List<ConversationMember>> getGroupMembers(
    String conversationId,
  ) async {
    if (_client == null) return [];
    final res = await _client
        .from('conversation_members')
        .select('*')
        .eq('conversation_id', conversationId)
        .order('joined_at', ascending: true);

    final rawList = List<Map<String, dynamic>>.from(res as List<dynamic>);
    final uids = rawList.map((e) => e['user_id'] as String).toSet();
    final profilesMap = await _fetchProfilesByIds(uids);

    return rawList.map((row) {
      final item = Map<String, dynamic>.from(row);
      item['profiles'] = profilesMap[row['user_id']];
      return ConversationMember.fromJson(item);
    }).toList();
  }

  Future<void> manageGroupMember({
    required String conversationId,
    required String targetUserId,
    required String action, // 'add', 'remove', 'set_role', 'leave'
    String role = 'member',
  }) async {
    if (_client == null) return;
    await _client.rpc(
      'manage_group_member',
      params: {
        'p_conv_id': conversationId,
        'p_target_user_id': targetUserId,
        'p_action': action,
        'p_role': role,
      },
    );
  }

  Future<void> updateGroupInfo(
    String conversationId, {
    String? title,
    String? description,
    bool? isAnnouncementOnly,
    XFile? avatarFile,
  }) async {
    if (_client == null) return;
    final updates = <String, dynamic>{};
    if (title != null) updates['title'] = title.trim();
    if (description != null) updates['description'] = description.trim();
    if (isAnnouncementOnly != null) {
      updates['is_announcement_only'] = isAnnouncementOnly;
    }
    if (avatarFile != null) {
      updates['avatar_url'] = await _storage.uploadGroupAvatar(
        conversationId: conversationId,
        file: avatarFile,
      );
    }
    if (updates.isNotEmpty) {
      await _client
          .from('conversations')
          .update(updates)
          .eq('id', conversationId);
    }
  }

  Future<void> deleteGroup(String conversationId) async {
    if (_client == null) return;
    await _client.from('conversations').delete().eq('id', conversationId);
  }

  Future<void> inviteUserToGroup(
    String conversationId,
    String targetUserId,
  ) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('group_invitations').upsert({
      'conversation_id': conversationId,
      'invited_user_id': targetUserId,
      'invited_by': currentUserId,
      'status': 'pending',
    });
  }

  Future<void> muteConversation(
    String conversationId,
    Duration? duration,
  ) async {
    if (_client == null || currentUserId == null) return;
    await _client
        .from('conversation_members')
        .update({
          'muted_until': duration != null
              ? DateTime.now().add(duration).toUtc().toIso8601String()
              : null,
        })
        .eq('conversation_id', conversationId)
        .eq('user_id', currentUserId!);
  }

  Future<void> blockUser(String targetUserId) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('blocks').upsert({
      'blocker_id': currentUserId,
      'blocked_id': targetUserId,
    });
  }

  Future<void> unblockUser(String targetUserId) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('blocks').delete().match({
      'blocker_id': currentUserId!,
      'blocked_id': targetUserId,
    });
  }

  Future<bool> isUserBlocked(String targetUserId) async {
    if (_client == null || currentUserId == null) return false;
    final res = await _client
        .from('blocks')
        .select('blocker_id')
        .eq('blocker_id', currentUserId!)
        .eq('blocked_id', targetUserId)
        .maybeSingle();
    return res != null;
  }

  Future<void> reportMessage({
    required String conversationId,
    required String messageId,
    required String reportedUserId,
    required String reason,
  }) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('reports').insert({
      'reporter_id': currentUserId,
      'conversation_id': conversationId,
      'message_id': messageId,
      'reported_user_id': reportedUserId,
      'reason': reason,
    });
  }
}

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  final storage = ref.watch(chatStorageServiceProvider);
  return ChatRepository(client, storage);
});

final conversationsListProvider = StreamProvider<List<Conversation>>((ref) {
  return ref.watch(chatRepositoryProvider).watchConversations();
});

final totalUnreadMessagesProvider = Provider<int>((ref) {
  final convs = ref.watch(conversationsListProvider).valueOrNull ?? [];
  return convs.fold<int>(0, (sum, c) => sum + c.unreadCount);
});
