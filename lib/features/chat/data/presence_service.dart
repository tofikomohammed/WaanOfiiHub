import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../models/user_presence.dart';

/// Manages real-time user presence (heartbeat with server expiration) & typing status.
class PresenceService with WidgetsBindingObserver {
  final SupabaseClient? _client;
  Timer? _heartbeatTimer;
  bool _started = false;

  PresenceService(this._client);

  String? get currentUserId => _client?.auth.currentUser?.id;

  void startHeartbeat() {
    if (_client == null || currentUserId == null || _started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    unawaited(sendHeartbeat(status: 'online'));
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 25),
      (_) => unawaited(sendHeartbeat(status: 'online')),
    );
  }

  void stopHeartbeat() {
    if (!_started) return;
    _started = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(setOffline());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_client == null || currentUserId == null) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(sendHeartbeat(status: 'online'));
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(setOffline());
    }
  }

  Future<void> sendHeartbeat({String status = 'online'}) async {
    if (_client == null || currentUserId == null) return;
    try {
      await _client.rpc('heartbeat_presence', params: {'p_status': status});
    } catch (_) {}
  }

  Future<void> setOffline() async {
    if (_client == null || currentUserId == null) return;
    try {
      await _client.rpc('set_user_offline');
    } catch (_) {}
  }

  Future<Map<String, UserPresence>> fetchPresenceSnapshot() async {
    if (_client == null) return {};
    try {
      final res = await _client.rpc('get_presence_snapshot');
      final list = res as List<dynamic>;
      return {
        for (final row in list)
          (row as Map<String, dynamic>)['user_id'] as String:
              UserPresence.fromJson(row),
      };
    } catch (_) {
      return {};
    }
  }

  /// Watches user_presence changes in realtime and resolves server-side
  /// expiration via get_presence_snapshot().
  Stream<Map<String, UserPresence>> watchPresenceMap() async* {
    if (_client == null) {
      yield {};
      return;
    }

    yield await fetchPresenceSnapshot();

    final controller = StreamController<Map<String, UserPresence>>();
    RealtimeChannel? channel;
    Timer? refreshTimer;

    try {
      channel = _client
          .channel('public:user_presence_watcher')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'user_presence',
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await fetchPresenceSnapshot());
              }
            },
          )
          .subscribe();

      // Periodically re-evaluate server heartbeat expiration (60s TTL)
      refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
        if (!controller.isClosed) {
          controller.add(await fetchPresenceSnapshot());
        }
      });

      yield* controller.stream;
    } finally {
      refreshTimer?.cancel();
      if (channel != null) {
        unawaited(_client.removeChannel(channel));
      }
      await controller.close();
    }
  }

  Future<void> setTypingStatus(String conversationId, bool isTyping) async {
    if (_client == null || currentUserId == null) return;
    try {
      await _client.rpc(
        'set_typing_status',
        params: {'p_conv_id': conversationId, 'p_is_typing': isTyping},
      );
    } catch (_) {}
  }

  Stream<List<TypingUser>> watchTypingUsers(String conversationId) async* {
    if (_client == null || currentUserId == null) {
      yield [];
      return;
    }

    Future<List<TypingUser>> fetchActive() async {
      try {
        final rows = await _client
            .from('typing_indicators')
            .select('conversation_id, user_id, updated_at')
            .eq('conversation_id', conversationId)
            .neq('user_id', currentUserId!);
        final rawList = List<Map<String, dynamic>>.from(rows as List);
        if (rawList.isEmpty) return [];

        final uids = rawList
            .map((r) => r['user_id'] as String)
            .toSet()
            .toList();
        final profRows = await _client
            .from('profiles')
            .select('id, display_name')
            .inFilter('id', uids);
        final names = {
          for (final p in (profRows as List))
            p['id'] as String: p['display_name'] as String? ?? 'Someone',
        };

        return rawList
            .map(
              (r) => TypingUser(
                conversationId: conversationId,
                userId: r['user_id'] as String,
                displayName: names[r['user_id']] ?? 'Someone',
                updatedAt: DateTime.parse(r['updated_at'] as String),
              ),
            )
            .where((u) => u.isActive)
            .toList();
      } catch (_) {
        return [];
      }
    }

    yield await fetchActive();

    final controller = StreamController<List<TypingUser>>();
    RealtimeChannel? channel;
    Timer? expiryTimer;

    try {
      channel = _client
          .channel('typing:$conversationId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'typing_indicators',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'conversation_id',
              value: conversationId,
            ),
            callback: (_) async {
              if (!controller.isClosed) {
                controller.add(await fetchActive());
              }
            },
          )
          .subscribe();

      // Auto-clear stale typing indicators on client after timeout
      expiryTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (!controller.isClosed) {
          controller.add(await fetchActive());
        }
      });

      yield* controller.stream;
    } finally {
      expiryTimer?.cancel();
      if (channel != null) {
        unawaited(_client.removeChannel(channel));
      }
      await controller.close();
    }
  }
}

final presenceServiceProvider = Provider<PresenceService>((ref) {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  final service = PresenceService(client);
  ref.onDispose(service.stopHeartbeat);
  return service;
});

final presenceMapProvider = StreamProvider<Map<String, UserPresence>>((ref) {
  return ref.watch(presenceServiceProvider).watchPresenceMap();
});

final typingUsersProvider = StreamProvider.family<List<TypingUser>, String>((
  ref,
  conversationId,
) {
  return ref.watch(presenceServiceProvider).watchTypingUsers(conversationId);
});
