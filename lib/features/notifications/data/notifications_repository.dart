import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../models/app_notification.dart';
import '../models/notification_preferences.dart';

class NotificationsRepository {
  final SupabaseClient? _client;

  NotificationsRepository(this._client);

  String? get currentUserId => _client?.auth.currentUser?.id;

  Future<List<AppNotification>> fetchNotifications({int limit = 60}) async {
    if (_client == null || currentUserId == null) return [];
    final res = await _client
        .from('notifications')
        .select('*')
        .eq('user_id', currentUserId!)
        .order('created_at', ascending: false)
        .limit(limit);
    return (res as List)
        .map((e) => AppNotification.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Stream<List<AppNotification>> watchNotifications() async* {
    if (_client == null || currentUserId == null) {
      yield [];
      return;
    }

    yield await fetchNotifications();

    final controller = StreamController<List<AppNotification>>();
    RealtimeChannel? channel;
    try {
      channel = _client
          .channel('notifs:$currentUserId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: currentUserId!,
            ),
            callback: (_) async {
              if (!controller.isClosed) {
                try {
                  controller.add(await fetchNotifications());
                } catch (_) {}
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

  Future<void> markAsRead(String notificationId) async {
    if (_client == null || currentUserId == null) return;
    await _client.rpc(
      'mark_notification_read',
      params: {'p_notification_id': notificationId},
    );
  }

  Future<void> markAllAsRead() async {
    if (_client == null || currentUserId == null) return;
    await _client.rpc('mark_all_notifications_read');
  }

  Future<void> deleteNotification(String notificationId) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('notifications').delete().eq('id', notificationId);
  }

  Future<NotificationPreferences> getPreferences() async {
    final uid = currentUserId;
    if (_client == null || uid == null) {
      return NotificationPreferences(userId: uid ?? '');
    }
    try {
      final res = await _client
          .from('user_preferences')
          .select()
          .eq('user_id', uid)
          .maybeSingle();
      if (res == null) {
        return NotificationPreferences(userId: uid);
      }
      return NotificationPreferences.fromJson(res);
    } catch (_) {
      return NotificationPreferences(userId: uid);
    }
  }

  Future<void> savePreferences(NotificationPreferences prefs) async {
    if (_client == null || currentUserId == null) return;
    await _client.from('user_preferences').upsert(prefs.toJson());
  }
}

final notificationsRepositoryProvider = Provider<NotificationsRepository>((
  ref,
) {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  return NotificationsRepository(client);
});

final notificationsStreamProvider = StreamProvider<List<AppNotification>>((
  ref,
) {
  return ref.watch(notificationsRepositoryProvider).watchNotifications();
});

final unreadNotificationsCountProvider = Provider<int>((ref) {
  final items = ref.watch(notificationsStreamProvider).valueOrNull ?? [];
  return items.where((n) => !n.isRead).length;
});

final notificationPreferencesProvider = FutureProvider<NotificationPreferences>(
  (ref) {
    return ref.watch(notificationsRepositoryProvider).getPreferences();
  },
);
