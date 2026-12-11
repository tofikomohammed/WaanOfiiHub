/// Model representing an in-app real-time notification
class AppNotification {
  final String id;
  final String userId;
  final String type;
  final String title;
  final String body;
  final String? actorId;
  final String? conversationId;
  final String? referenceId;
  final bool isRead;
  final DateTime? readAt;
  final DateTime createdAt;

  const AppNotification({
    required this.id,
    required this.userId,
    required this.type,
    required this.title,
    this.body = '',
    this.actorId,
    this.conversationId,
    this.referenceId,
    this.isRead = false,
    this.readAt,
    required this.createdAt,
  });

  factory AppNotification.fromJson(Map<String, dynamic> json) {
    return AppNotification(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      type: json['type'] as String? ?? 'private_message',
      title: json['title'] as String? ?? 'Notification',
      body: json['body'] as String? ?? '',
      actorId: json['actor_id'] as String?,
      conversationId: json['conversation_id'] as String?,
      referenceId: json['reference_id'] as String?,
      isRead: json['is_read'] as bool? ?? false,
      readAt: json['read_at'] != null
          ? DateTime.tryParse(json['read_at'] as String)
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : DateTime.now(),
    );
  }
}
