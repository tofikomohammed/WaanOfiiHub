/// Emoji reaction attached to a chat message
class MessageReaction {
  final String messageId;
  final String userId;
  final String emoji;

  const MessageReaction({
    required this.messageId,
    required this.userId,
    required this.emoji,
  });

  factory MessageReaction.fromJson(Map<String, dynamic> json) {
    return MessageReaction(
      messageId: json['message_id'] as String,
      userId: json['user_id'] as String,
      emoji: json['emoji'] as String,
    );
  }
}

/// Model representing individual chat messages
class ChatMessage {
  final String id;
  final String conversationId;
  final String senderId;
  final String? senderName;
  final String? senderAvatarUrl;
  final String type; // 'text', 'image', 'audio', 'video', 'file', 'system'
  final String body;
  final String? mediaPath;
  final String? mediaMime;
  final int? mediaSize;
  final int? mediaDurationSeconds;
  final String? attachmentName;
  final String? replyToId;
  final String? replyPreviewText;
  final String? replySenderName;
  final String? forwardedFromId;
  final DateTime createdAt;
  final DateTime? editedAt;
  final DateTime? pinnedAt;
  final String? pinnedBy;
  final bool deletedForEveryone;
  final bool isDelivered;
  final bool isRead;
  final List<MessageReaction> reactions;

  const ChatMessage({
    required this.id,
    required this.conversationId,
    required this.senderId,
    this.senderName,
    this.senderAvatarUrl,
    required this.type,
    required this.body,
    this.mediaPath,
    this.mediaMime,
    this.mediaSize,
    this.mediaDurationSeconds,
    this.attachmentName,
    this.replyToId,
    this.replyPreviewText,
    this.replySenderName,
    this.forwardedFromId,
    required this.createdAt,
    this.editedAt,
    this.pinnedAt,
    this.pinnedBy,
    this.deletedForEveryone = false,
    this.isDelivered = true,
    this.isRead = false,
    this.reactions = const [],
  });

  bool get isPinned => pinnedAt != null;
  bool get isEdited => editedAt != null;
  bool get isForwarded => forwardedFromId != null;

  factory ChatMessage.fromJson(
    Map<String, dynamic> json, {
    String? currentUserId,
  }) {
    final senderProfile = json['profiles'] as Map<String, dynamic>?;
    final rawReceipts = json['message_receipts'] as List<dynamic>? ?? [];
    final rawReactions = json['message_reactions'] as List<dynamic>? ?? [];

    final senderId = json['sender_id'] as String;
    final hasOtherRead = rawReceipts.any((r) {
      final map = r as Map<String, dynamic>;
      return map['user_id'] != senderId && map['read_at'] != null;
    });
    final hasOtherDelivered = rawReceipts.any((r) {
      final map = r as Map<String, dynamic>;
      return map['user_id'] != senderId;
    });

    return ChatMessage(
      id: json['id'] as String,
      conversationId: json['conversation_id'] as String,
      senderId: senderId,
      senderName: senderProfile?['display_name'] as String?,
      senderAvatarUrl: senderProfile?['avatar_url'] as String?,
      type: json['type'] as String? ?? 'text',
      body: json['body'] as String? ?? '',
      mediaPath: json['media_path'] as String?,
      mediaMime: json['media_mime'] as String?,
      mediaSize: (json['media_size'] as num?)?.toInt(),
      mediaDurationSeconds: (json['media_duration_seconds'] as num?)?.toInt(),
      attachmentName: json['attachment_name'] as String?,
      replyToId: json['reply_to_id'] as String?,
      replyPreviewText: json['reply_preview_text'] as String?,
      replySenderName: json['reply_sender_name'] as String?,
      forwardedFromId: json['forwarded_from_id'] as String?,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : DateTime.now(),
      editedAt: json['edited_at'] != null
          ? DateTime.tryParse(json['edited_at'] as String)
          : null,
      pinnedAt: json['pinned_at'] != null
          ? DateTime.tryParse(json['pinned_at'] as String)
          : null,
      pinnedBy: json['pinned_by'] as String?,
      deletedForEveryone: json['deleted_for_everyone'] as bool? ?? false,
      isDelivered: hasOtherDelivered || currentUserId == null || true,
      isRead: hasOtherRead,
      reactions: rawReactions
          .map((e) => MessageReaction.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  ChatMessage copyWith({
    String? senderName,
    String? senderAvatarUrl,
    String? body,
    DateTime? editedAt,
    DateTime? pinnedAt,
    String? pinnedBy,
    bool? deletedForEveryone,
    bool? isDelivered,
    bool? isRead,
    List<MessageReaction>? reactions,
    String? replyPreviewText,
    String? replySenderName,
  }) {
    return ChatMessage(
      id: id,
      conversationId: conversationId,
      senderId: senderId,
      senderName: senderName ?? this.senderName,
      senderAvatarUrl: senderAvatarUrl ?? this.senderAvatarUrl,
      type: type,
      body: body ?? this.body,
      mediaPath: mediaPath,
      mediaMime: mediaMime,
      mediaSize: mediaSize,
      mediaDurationSeconds: mediaDurationSeconds,
      attachmentName: attachmentName,
      replyToId: replyToId,
      replyPreviewText: replyPreviewText ?? this.replyPreviewText,
      replySenderName: replySenderName ?? this.replySenderName,
      forwardedFromId: forwardedFromId,
      createdAt: createdAt,
      editedAt: editedAt ?? this.editedAt,
      pinnedAt: pinnedAt ?? this.pinnedAt,
      pinnedBy: pinnedBy ?? this.pinnedBy,
      deletedForEveryone: deletedForEveryone ?? this.deletedForEveryone,
      isDelivered: isDelivered ?? this.isDelivered,
      isRead: isRead ?? this.isRead,
      reactions: reactions ?? this.reactions,
    );
  }
}
