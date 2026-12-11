/// Model representing a Voice, Video, or Group Call session
class CallSession {
  final String id;
  final String? conversationId;
  final String initiatorId;
  final String? initiatorName;
  final String callType; // 'voice', 'video', 'group'
  final String? title;
  final String status; // 'ringing', 'active', 'ended', 'missed', 'declined'
  final String? sfuRoomId;
  final DateTime startedAt;
  final DateTime? answeredAt;
  final DateTime? endedAt;
  final List<CallParticipant> participants;

  const CallSession({
    required this.id,
    this.conversationId,
    required this.initiatorId,
    this.initiatorName,
    required this.callType,
    this.title,
    required this.status,
    this.sfuRoomId,
    required this.startedAt,
    this.answeredAt,
    this.endedAt,
    this.participants = const [],
  });

  factory CallSession.fromJson(Map<String, dynamic> json) {
    final rawParticipants = json['call_participants'] as List<dynamic>? ?? [];
    final initiatorProfile = json['profiles'] as Map<String, dynamic>?;
    return CallSession(
      id: json['id'] as String,
      conversationId: json['conversation_id'] as String?,
      initiatorId: json['initiator_id'] as String,
      initiatorName: initiatorProfile?['display_name'] as String?,
      callType: json['call_type'] as String? ?? 'voice',
      title: json['title'] as String?,
      status: json['status'] as String? ?? 'ringing',
      sfuRoomId: json['sfu_room_id'] as String?,
      startedAt: json['started_at'] != null
          ? DateTime.parse(json['started_at'] as String)
          : DateTime.now(),
      answeredAt: json['answered_at'] != null
          ? DateTime.tryParse(json['answered_at'] as String)
          : null,
      endedAt: json['ended_at'] != null
          ? DateTime.tryParse(json['ended_at'] as String)
          : null,
      participants: rawParticipants
          .map((e) => CallParticipant.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// Participant state inside an active or historical call
class CallParticipant {
  final String callId;
  final String userId;
  final String displayName;
  final String? avatarUrl;
  final String role; // 'host', 'participant'
  final String
  status; // 'invited', 'ringing', 'joined', 'declined', 'left', 'missed'
  final bool isMuted;
  final bool isCameraOn;

  const CallParticipant({
    required this.callId,
    required this.userId,
    this.displayName = 'Participant',
    this.avatarUrl,
    this.role = 'participant',
    this.status = 'invited',
    this.isMuted = false,
    this.isCameraOn = false,
  });

  factory CallParticipant.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'] as Map<String, dynamic>?;
    return CallParticipant(
      callId: json['call_id'] as String,
      userId: json['user_id'] as String,
      displayName: profile?['display_name'] as String? ?? 'Participant',
      avatarUrl: profile?['avatar_url'] as String?,
      role: json['role'] as String? ?? 'participant',
      status: json['status'] as String? ?? 'invited',
      isMuted: json['is_muted'] as bool? ?? false,
      isCameraOn: json['is_camera_on'] as bool? ?? false,
    );
  }
}
