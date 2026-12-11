/// User notification preference settings
class NotificationPreferences {
  final String userId;
  final bool notifyPrivateMessages;
  final bool notifyGroupMessages;
  final bool notifyCalls;
  final bool notifyContactOnline;
  final bool notifyGroupActivity;
  final bool pushEnabled;

  const NotificationPreferences({
    required this.userId,
    this.notifyPrivateMessages = true,
    this.notifyGroupMessages = true,
    this.notifyCalls = true,
    this.notifyContactOnline = false,
    this.notifyGroupActivity = true,
    this.pushEnabled = true,
  });

  factory NotificationPreferences.fromJson(Map<String, dynamic> json) {
    return NotificationPreferences(
      userId: json['user_id'] as String,
      notifyPrivateMessages: json['notify_private_messages'] as bool? ?? true,
      notifyGroupMessages: json['notify_group_messages'] as bool? ?? true,
      notifyCalls: json['notify_calls'] as bool? ?? true,
      notifyContactOnline: json['notify_contact_online'] as bool? ?? false,
      notifyGroupActivity: json['notify_group_activity'] as bool? ?? true,
      pushEnabled: json['push_enabled'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'user_id': userId,
      'notify_private_messages': notifyPrivateMessages,
      'notify_group_messages': notifyGroupMessages,
      'notify_calls': notifyCalls,
      'notify_contact_online': notifyContactOnline,
      'notify_group_activity': notifyGroupActivity,
      'push_enabled': pushEnabled,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  NotificationPreferences copyWith({
    bool? notifyPrivateMessages,
    bool? notifyGroupMessages,
    bool? notifyCalls,
    bool? notifyContactOnline,
    bool? notifyGroupActivity,
    bool? pushEnabled,
  }) {
    return NotificationPreferences(
      userId: userId,
      notifyPrivateMessages:
          notifyPrivateMessages ?? this.notifyPrivateMessages,
      notifyGroupMessages: notifyGroupMessages ?? this.notifyGroupMessages,
      notifyCalls: notifyCalls ?? this.notifyCalls,
      notifyContactOnline: notifyContactOnline ?? this.notifyContactOnline,
      notifyGroupActivity: notifyGroupActivity ?? this.notifyGroupActivity,
      pushEnabled: pushEnabled ?? this.pushEnabled,
    );
  }
}
