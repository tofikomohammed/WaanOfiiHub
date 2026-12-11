/// Model representing direct, group, or community channel conversations
class Conversation {
  final String id;
  final String type; // 'direct', 'group', 'community'
  final String title;
  final String? avatarUrl;
  final String? description;
  final String? createdBy;
  final bool isAnnouncementOnly;
  final bool isOpen;
  final String? lastMessageText;
  final DateTime? lastMessageAt;
  final DateTime createdAt;
  final int unreadCount;
  final String? otherUserId;
  final String? otherUserPublicId;
  final String? otherUserAvatar;
  final DateTime? otherUserLastSeen;
  final bool otherUserShowLastSeen;
  final String myRole; // 'owner', 'admin', 'member'
  final DateTime? mutedUntil;
  final bool isArchived;

  const Conversation({
    required this.id,
    required this.type,
    required this.title,
    this.avatarUrl,
    this.description,
    this.createdBy,
    this.isAnnouncementOnly = false,
    this.isOpen = true,
    this.lastMessageText,
    this.lastMessageAt,
    required this.createdAt,
    this.unreadCount = 0,
    this.otherUserId,
    this.otherUserPublicId,
    this.otherUserAvatar,
    this.otherUserLastSeen,
    this.otherUserShowLastSeen = true,
    this.myRole = 'member',
    this.mutedUntil,
    this.isArchived = false,
  });

  bool get isGroup => type == 'group' || type == 'community';
  bool get isMuted => mutedUntil != null && mutedUntil!.isAfter(DateTime.now());

  factory Conversation.fromJson(
    Map<String, dynamic> json, {
    String? currentUserId,
  }) {
    String derivedTitle = json['title'] as String? ?? 'Conversation';
    String? otherId;
    String? otherPublicId;
    String? otherAvatar;
    DateTime? otherLastSeen;
    bool otherShowLastSeen = true;

    if (json['type'] == 'direct') {
      final u1 = json['direct_user1'] as String?;
      final u2 = json['direct_user2'] as String?;
      otherId = (u1 == currentUserId) ? u2 : u1;

      if (json['other_user'] != null) {
        final other = json['other_user'] as Map<String, dynamic>;
        derivedTitle = other['display_name'] as String? ?? 'Direct Chat';
        otherPublicId = other['public_id'] as String?;
        otherAvatar = other['avatar_url'] as String?;
        otherShowLastSeen = other['show_last_seen'] as bool? ?? true;
        if (other['last_seen_at'] != null) {
          otherLastSeen = DateTime.tryParse(other['last_seen_at'] as String);
        }
      }
    }

    return Conversation(
      id: json['id'] as String,
      type: json['type'] as String? ?? 'direct',
      title: derivedTitle,
      avatarUrl: json['avatar_url'] as String? ?? otherAvatar,
      description: json['description'] as String?,
      createdBy: json['created_by'] as String?,
      isAnnouncementOnly: json['is_announcement_only'] as bool? ?? false,
      isOpen: json['is_open'] as bool? ?? true,
      lastMessageText: json['last_message_text'] as String?,
      lastMessageAt: json['last_message_at'] != null
          ? DateTime.tryParse(json['last_message_at'] as String)
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : DateTime.now(),
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      otherUserId: otherId,
      otherUserPublicId: otherPublicId,
      otherUserAvatar: otherAvatar,
      otherUserLastSeen: otherLastSeen,
      otherUserShowLastSeen: otherShowLastSeen,
      myRole: json['my_role'] as String? ?? 'member',
      mutedUntil: json['muted_until'] != null
          ? DateTime.tryParse(json['muted_until'] as String)
          : null,
      isArchived: json['is_archived'] as bool? ?? false,
    );
  }
}
