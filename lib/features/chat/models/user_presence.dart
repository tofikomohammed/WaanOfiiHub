/// Real-time presence state evaluated with server heartbeat expiration
class UserPresence {
  final String userId;
  final bool isOnline;
  final String status; // 'online', 'away', 'offline'
  final DateTime? lastSeenAt;
  final bool showLastSeen;

  const UserPresence({
    required this.userId,
    this.isOnline = false,
    this.status = 'offline',
    this.lastSeenAt,
    this.showLastSeen = true,
  });

  factory UserPresence.fromJson(Map<String, dynamic> json) {
    final lastSeenRaw = json['last_seen_at'] as String?;
    return UserPresence(
      userId: json['user_id'] as String,
      isOnline: json['is_online'] as bool? ?? false,
      status: json['status'] as String? ?? 'offline',
      lastSeenAt: lastSeenRaw != null ? DateTime.tryParse(lastSeenRaw) : null,
      showLastSeen: json['show_last_seen'] as bool? ?? true,
    );
  }
}

/// Active typing status inside a conversation
class TypingUser {
  final String conversationId;
  final String userId;
  final String displayName;
  final DateTime updatedAt;

  const TypingUser({
    required this.conversationId,
    required this.userId,
    required this.displayName,
    required this.updatedAt,
  });

  bool get isActive =>
      DateTime.now().toUtc().difference(updatedAt.toUtc()).inSeconds <= 6;
}
