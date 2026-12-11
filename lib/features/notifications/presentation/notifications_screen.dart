import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/router/route_names.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../data/notifications_repository.dart';
import '../models/app_notification.dart';
import '../models/notification_preferences.dart';

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  String _filterType = 'all';

  @override
  Widget build(BuildContext context) {
    final notifsAsync = ref.watch(notificationsStreamProvider);
    final prefsAsync = ref.watch(notificationPreferencesProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications Center'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.done_all_rounded, size: 18),
            label: const Text('Mark all read'),
            onPressed: () async {
              await ref.read(notificationsRepositoryProvider).markAllAsRead();
              ref.invalidate(notificationsStreamProvider);
            },
          ),
          IconButton(
            icon: const Icon(Icons.tune_rounded),
            tooltip: 'Notification Preferences',
            onPressed: () =>
                _showPreferencesDialog(context, prefsAsync.valueOrNull),
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Row(
              children: [
                _chip('All', 'all'),
                const SizedBox(width: 8),
                _chip('Messages', 'messages'),
                const SizedBox(width: 8),
                _chip('Calls & Missed', 'calls'),
                const SizedBox(width: 8),
                _chip('Groups', 'groups'),
                const SizedBox(width: 8),
                _chip('Contacts Online', 'contact_online'),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: notifsAsync.when(
              loading: () =>
                  const LoadingIndicator(message: 'Loading notifications...'),
              error: (err, _) => ErrorView(
                message: 'Unable to load notifications',
                technicalDetails: err.toString(),
                onRetry: () => ref.invalidate(notificationsStreamProvider),
              ),
              data: (items) {
                final filtered = items.where((n) {
                  if (_filterType == 'all') return true;
                  if (_filterType == 'messages') {
                    return n.type == 'private_message' ||
                        n.type == 'group_message';
                  }
                  if (_filterType == 'calls') {
                    return n.type == 'voice_call' ||
                        n.type == 'video_call' ||
                        n.type == 'group_call' ||
                        n.type == 'missed_call';
                  }
                  if (_filterType == 'groups') {
                    return n.type == 'group_message' ||
                        n.type == 'group_activity' ||
                        n.type == 'group_call';
                  }
                  return n.type == _filterType;
                }).toList();

                if (filtered.isEmpty) {
                  return const EmptyState(
                    icon: Icons.notifications_none_rounded,
                    title: 'No Notifications',
                    subtitle: 'New messages, calls, group activity, and optional contact alerts will appear here in real time.',
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final n = filtered[index];
                    return _buildNotificationCard(context, theme, n);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, String key) {
    final selected = _filterType == key;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _filterType = key),
    );
  }

  Widget _buildNotificationCard(
    BuildContext context,
    ThemeData theme,
    AppNotification n,
  ) {
    final iconData = switch (n.type) {
      'private_message' => Icons.chat_bubble_outline_rounded,
      'group_message' => Icons.group_outlined,
      'voice_call' => Icons.call_rounded,
      'video_call' => Icons.videocam_rounded,
      'group_call' => Icons.groups_rounded,
      'missed_call' => Icons.call_missed_rounded,
      'contact_online' => Icons.circle,
      _ => Icons.notifications_outlined,
    };
    final iconColor = switch (n.type) {
      'missed_call' => Colors.redAccent,
      'contact_online' => Colors.green,
      'voice_call' || 'video_call' || 'group_call' => Colors.teal,
      _ => theme.colorScheme.primary,
    };

    return Card(
      color: n.isRead
          ? null
          : theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: iconColor.withValues(alpha: 0.14),
          child: Icon(iconData, color: iconColor, size: 20),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                n.title,
                style: TextStyle(
                  fontWeight: n.isRead ? FontWeight.w500 : FontWeight.bold,
                ),
              ),
            ),
            if (!n.isRead)
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (n.body.isNotEmpty) Text(n.body),
            const SizedBox(height: 2),
            Text(
              DateFormat.MMMd().add_jm().format(n.createdAt.toLocal()),
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
            ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          onSelected: (action) async {
            final repo = ref.read(notificationsRepositoryProvider);
            if (action == 'read') {
              await repo.markAsRead(n.id);
              ref.invalidate(notificationsStreamProvider);
            } else if (action == 'delete') {
              await repo.deleteNotification(n.id);
              ref.invalidate(notificationsStreamProvider);
            }
          },
          itemBuilder: (_) => [
            if (!n.isRead)
              const PopupMenuItem(value: 'read', child: Text('Mark as read')),
            const PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
        onTap: () async {
          if (!n.isRead) {
            await ref.read(notificationsRepositoryProvider).markAsRead(n.id);
            ref.invalidate(notificationsStreamProvider);
          }
          if (!context.mounted) return;
          if (n.conversationId != null) {
            unawaited(context.push('/chat/${n.conversationId}'));
          } else if (n.type == 'voice_call' || n.type == 'missed_call') {
            context.go(RouteNames.voiceCalls);
          } else if (n.type == 'video_call') {
            context.go(RouteNames.videoCalls);
          } else if (n.type == 'group_call') {
            context.go(RouteNames.groupCalls);
          }
        },
      ),
    );
  }

  Future<void> _showPreferencesDialog(
    BuildContext context,
    NotificationPreferences? current,
  ) async {
    var prefs = current ?? const NotificationPreferences(userId: '');
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Notification Preferences'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  title: const Text('Private messages'),
                  value: prefs.notifyPrivateMessages,
                  onChanged: (v) => setDialogState(
                    () => prefs = prefs.copyWith(notifyPrivateMessages: v),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Group messages'),
                  value: prefs.notifyGroupMessages,
                  onChanged: (v) => setDialogState(
                    () => prefs = prefs.copyWith(notifyGroupMessages: v),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Incoming & missed calls'),
                  value: prefs.notifyCalls,
                  onChanged: (v) => setDialogState(
                    () => prefs = prefs.copyWith(notifyCalls: v),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Contact online alerts'),
                  subtitle: const Text('Notify me when contacts come online'),
                  value: prefs.notifyContactOnline,
                  onChanged: (v) => setDialogState(
                    () => prefs = prefs.copyWith(notifyContactOnline: v),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Group activity updates'),
                  value: prefs.notifyGroupActivity,
                  onChanged: (v) => setDialogState(
                    () => prefs = prefs.copyWith(notifyGroupActivity: v),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final repo = ref.read(notificationsRepositoryProvider);
                final uid = repo.currentUserId;
                if (uid != null) {
                  await repo.savePreferences(
                    NotificationPreferences(
                      userId: uid,
                      notifyPrivateMessages: prefs.notifyPrivateMessages,
                      notifyGroupMessages: prefs.notifyGroupMessages,
                      notifyCalls: prefs.notifyCalls,
                      notifyContactOnline: prefs.notifyContactOnline,
                      notifyGroupActivity: prefs.notifyGroupActivity,
                      pushEnabled: prefs.pushEnabled,
                    ),
                  );
                  ref.invalidate(notificationPreferencesProvider);
                }
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
