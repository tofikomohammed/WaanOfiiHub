import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../models/call_session.dart';

class CallsRepository {
  final SupabaseClient? _client;

  CallsRepository(this._client);

  String? get currentUserId => _client?.auth.currentUser?.id;

  Future<Map<String, Map<String, dynamic>>> _fetchProfiles(
    Set<String> ids,
  ) async {
    if (_client == null || ids.isEmpty) return {};
    try {
      final rows = await _client
          .from('profiles')
          .select('id, display_name, avatar_url')
          .inFilter('id', ids.toList());
      return {
        for (final r in (rows as List<dynamic>))
          (r as Map<String, dynamic>)['id'] as String: r,
      };
    } catch (_) {
      return {};
    }
  }

  Future<CallSession?> getCallSession(String callId) async {
    if (_client == null) return null;
    final res = await _client
        .from('call_sessions')
        .select('*')
        .eq('id', callId)
        .maybeSingle();
    if (res == null) return null;

    final participantsRes = await _client
        .from('call_participants')
        .select('*')
        .eq('call_id', callId);
    final rawParticipants = List<Map<String, dynamic>>.from(
      participantsRes as List<dynamic>,
    );

    final ids = <String>{
      res['initiator_id'] as String,
      ...rawParticipants.map((p) => p['user_id'] as String),
    };
    final profilesMap = await _fetchProfiles(ids);

    final map = Map<String, dynamic>.from(res);
    map['profiles'] = profilesMap[res['initiator_id']];
    map['call_participants'] = rawParticipants.map((p) {
      final copy = Map<String, dynamic>.from(p);
      copy['profiles'] = profilesMap[p['user_id']];
      return copy;
    }).toList();

    return CallSession.fromJson(map);
  }

  Future<List<CallSession>> getCallHistory({String? callType}) async {
    if (_client == null || currentUserId == null) return [];

    try {
      var query = _client.from('call_sessions').select('*');
      if (callType != null && callType.isNotEmpty) {
        query = query.eq('call_type', callType);
      }
      final res = await query.order('started_at', ascending: false).limit(40);
      final sessions = List<Map<String, dynamic>>.from(res as List<dynamic>);
      if (sessions.isEmpty) return [];

      final callIds = sessions.map((s) => s['id'] as String).toList();
      final pRows = await _client
          .from('call_participants')
          .select('*')
          .inFilter('call_id', callIds);
      final allParts = List<Map<String, dynamic>>.from(pRows as List<dynamic>);

      final userIds = <String>{
        for (final s in sessions) s['initiator_id'] as String,
        for (final p in allParts) p['user_id'] as String,
      };
      final profilesMap = await _fetchProfiles(userIds);

      final partsByCall = <String, List<Map<String, dynamic>>>{};
      for (final p in allParts) {
        final cid = p['call_id'] as String;
        final copy = Map<String, dynamic>.from(p);
        copy['profiles'] = profilesMap[p['user_id']];
        partsByCall.putIfAbsent(cid, () => []).add(copy);
      }

      return sessions.map((s) {
        final copy = Map<String, dynamic>.from(s);
        copy['profiles'] = profilesMap[s['initiator_id']];
        copy['call_participants'] = partsByCall[s['id']] ?? const [];
        return CallSession.fromJson(copy);
      }).toList();
    } catch (_) {
      return [];
    }
  }

  /// Watches incoming ringing calls addressed to the current user.
  Stream<CallSession?> watchIncomingCall() async* {
    if (_client == null || currentUserId == null) {
      yield null;
      return;
    }

    Future<CallSession?> findRinging() async {
      try {
        final rows = await _client
            .from('call_participants')
            .select('call_id')
            .eq('user_id', currentUserId!)
            .eq('status', 'ringing');
        final list = rows as List<dynamic>;
        if (list.isEmpty) return null;
        final callId =
            (list.first as Map<String, dynamic>)['call_id'] as String;
        final session = await getCallSession(callId);
        if (session == null ||
            (session.status != 'ringing' && session.status != 'active')) {
          return null;
        }
        if (session.initiatorId == currentUserId) return null;
        return session;
      } catch (_) {
        return null;
      }
    }

    yield await findRinging();

    final controller = StreamController<CallSession?>();
    RealtimeChannel? channel;
    try {
      channel = _client
          .channel('incoming_calls:$currentUserId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'call_participants',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: currentUserId!,
            ),
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await findRinging());
              }
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'call_sessions',
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await findRinging());
              }
            },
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

  Stream<CallSession?> watchCallSession(String callId) async* {
    if (_client == null) {
      yield null;
      return;
    }
    yield await getCallSession(callId);

    final controller = StreamController<CallSession?>();
    RealtimeChannel? channel;
    try {
      channel = _client
          .channel('call_session:$callId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'call_sessions',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'id',
              value: callId,
            ),
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await getCallSession(callId));
              }
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'call_participants',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'call_id',
              value: callId,
            ),
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await getCallSession(callId));
              }
            },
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

  Future<String?> startCall({
    required String callType,
    required List<String> participantIds,
    String? conversationId,
    String? title,
  }) async {
    if (_client == null || currentUserId == null) return null;
    final res = await _client.rpc(
      'start_call_session',
      params: {
        'p_call_type': callType,
        'p_participant_ids': participantIds,
        'p_conversation_id': conversationId,
        'p_title': title,
      },
    );
    return res as String?;
  }

  Future<void> respondToCall(
    String callId, {
    required bool accept,
    bool withCamera = false,
  }) async {
    if (_client == null) return;
    await _client.rpc(
      'respond_to_call',
      params: {
        'p_call_id': callId,
        'p_accept': accept,
        'p_with_camera': withCamera,
      },
    );
  }

  Future<void> endCall(String callId, {bool endForAll = false}) async {
    if (_client == null) return;
    await _client.rpc(
      'end_call_session',
      params: {'p_call_id': callId, 'p_end_for_all': endForAll},
    );
  }

  Future<void> inviteGroupParticipants(
    String callId,
    List<String> userIds,
  ) async {
    if (_client == null || userIds.isEmpty) return;
    final rows = userIds
        .map(
          (uid) => {
            'call_id': callId,
            'user_id': uid,
            'role': 'participant',
            'status': 'ringing',
          },
        )
        .toList();
    await _client.from('call_participants').upsert(rows);
  }

  Future<void> updateMyMediaState(
    String callId, {
    bool? isMuted,
    bool? isCameraOn,
  }) async {
    if (_client == null || currentUserId == null) return;
    final updates = <String, dynamic>{};
    if (isMuted != null) updates['is_muted'] = isMuted;
    if (isCameraOn != null) updates['is_camera_on'] = isCameraOn;
    if (updates.isEmpty) return;
    await _client
        .from('call_participants')
        .update(updates)
        .eq('call_id', callId)
        .eq('user_id', currentUserId!);
  }

  Future<void> removeGroupParticipant(String callId, String userId) async {
    if (_client == null) return;
    await _client
        .from('call_participants')
        .update({
          'status': 'left',
          'left_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('call_id', callId)
        .eq('user_id', userId);
  }

  Future<void> sendSignal({
    required String callId,
    String? recipientId,
    required String signalType,
    required Map<String, dynamic> payload,
  }) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('call_signals').insert({
      'call_id': callId,
      'sender_id': currentUserId,
      'recipient_id': recipientId,
      'signal_type': signalType,
      'payload': payload,
    });
  }

  Stream<Map<String, dynamic>> watchSignals(String callId) {
    if (_client == null || currentUserId == null) {
      return const Stream.empty();
    }

    final controller = StreamController<Map<String, dynamic>>();
    RealtimeChannel? channel;
    final seenIds = <String>{};

    // Fetch existing signals + subscribe to newly inserted ones
    () async {
      try {
        final existing = await _client
            .from('call_signals')
            .select('*')
            .eq('call_id', callId)
            .order('created_at', ascending: true);
        for (final row in (existing as List<dynamic>)) {
          final map = row as Map<String, dynamic>;
          final id = map['id'] as String;
          if (seenIds.add(id) && map['sender_id'] != currentUserId) {
            final recipient = map['recipient_id'] as String?;
            if (recipient == null || recipient == currentUserId) {
              if (!controller.isClosed) controller.add(map);
            }
          }
        }
      } catch (_) {}

      channel = _client
          .channel('call_signals:$callId:$currentUserId')
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'call_signals',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'call_id',
              value: callId,
            ),
            callback: (payload) {
              final map = payload.newRecord;
              final id = map['id'] as String?;
              if (id == null || !seenIds.add(id)) return;
              if (map['sender_id'] == currentUserId) return;
              final recipient = map['recipient_id'] as String?;
              if (recipient == null || recipient == currentUserId) {
                if (!controller.isClosed) controller.add(map);
              }
            },
          )
          .subscribe();
    }();

    controller.onCancel = () async {
      if (channel != null) {
        await _client.removeChannel(channel!);
      }
      await controller.close();
    };

    return controller.stream;
  }

  /// Requests an SFU token from the `livekit-token` Supabase Edge Function when deployed,
  /// returning `{mode: 'sfu', url, token}` or falling back gracefully to `{mode: 'webrtc_mesh'}`.
  Future<Map<String, dynamic>> requestSfuToken({
    required String callId,
    required String roomName,
  }) async {
    if (_client == null) return {'mode': 'webrtc_mesh'};
    try {
      final resp = await _client.functions.invoke(
        'livekit-token',
        body: {'callId': callId, 'roomName': roomName},
      );
      if (resp.data is Map<String, dynamic>) {
        return resp.data as Map<String, dynamic>;
      }
      return {'mode': 'webrtc_mesh'};
    } catch (_) {
      return {'mode': 'webrtc_mesh'};
    }
  }
}

final callsRepositoryProvider = Provider<CallsRepository>((ref) {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  return CallsRepository(client);
});

final incomingCallProvider = StreamProvider<CallSession?>((ref) {
  return ref.watch(callsRepositoryProvider).watchIncomingCall();
});

final callHistoryProvider = FutureProvider.family<List<CallSession>, String?>((
  ref,
  callType,
) {
  return ref.watch(callsRepositoryProvider).getCallHistory(callType: callType);
});
