/// Member metadata and role within a group/community/direct conversation
class ConversationMember {
  final String conversationId;
  final String userId;
  final String displayName;
  final String publicId;
  final String? avatarUrl;
  final String role; // 'owner', 'admin', 'member'
  final DateTime joinedAt;

  const ConversationMember({
    required this.conversationId,
    required this.userId,
    required this.displayName,
    required this.publicId,
    this.avatarUrl,
    this.role = 'member',
    required this.joinedAt,
  });

  bool get isAdminOrOwner => role == 'owner' || role == 'admin';

  factory ConversationMember.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'] as Map<String, dynamic>?;
    return ConversationMember(
      conversationId: json['conversation_id'] as String,
      userId: json['user_id'] as String,
      displayName: profile?['display_name'] as String? ?? 'Member',
      publicId: profile?['public_id'] as String? ?? '',
      avatarUrl: profile?['avatar_url'] as String?,
      role: json['role'] as String? ?? 'member',
      joinedAt: json['joined_at'] != null
          ? DateTime.parse(json['joined_at'] as String)
          : DateTime.now(),
    );
  }
}
