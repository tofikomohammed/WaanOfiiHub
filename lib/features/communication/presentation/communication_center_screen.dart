import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/models/user_profile.dart';
import '../../../core/router/route_names.dart';
import '../../../core/theme/app_colors.dart';
import '../../calls/data/calls_repository.dart';
import '../../chat/data/chat_repository.dart';
import '../../chat/data/presence_service.dart';
import '../../chat/models/conversation.dart';
import '../../chat/models/user_presence.dart';
import '../../notifications/data/notifications_repository.dart';
import '../../profile/data/profile_repository.dart';

/// Dedicated Communication Hub uniting recent conversations, online users,
/// active groups, unread messages, activity feed, and instant call/chat actions.
class CommunicationCenterScreen extends ConsumerWidget {
  const CommunicationCenterScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final convs = ref.watch(conversationsListProvider).valueOrNull ?? [];
    final users = ref.watch(allUsersProvider).valueOrNull ?? [];
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final notifs = ref.watch(notificationsStreamProvider).valueOrNull ?? [];
    final unreadTotal = ref.watch(totalUnreadMessagesProvider);

    final onlineUsers = users
        .where((u) => presenceMap[u.id]?.isOnline == true)
        .toList();
    final activeGroups = convs.where((c) => c.isGroup).toList();
    final theme = Theme.of(context);

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(conversationsListProvider);
          ref.invalidate(allUsersProvider);
          ref.invalidate(presenceMapProvider);
          ref.invalidate(notificationsStreamProvider);
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1240),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header & Quick Action Buttons
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    runSpacing: 12,
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Communication Center',
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Connect instantly with registered members via real-time chat, groups, voice & video calls.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            icon: const Icon(
                              Icons.person_search_rounded,
                              size: 18,
                            ),
                            label: const Text('Start Chat'),
                            onPressed: () => context.push('/contacts/search'),
                          ),
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.group_add_rounded, size: 18),
                            label: const Text('Create Group'),
                            onPressed: () => context.push('/chat/create-group'),
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.call_outlined, size: 18),
                            label: const Text('Voice Call'),
                            onPressed: () => context.go(RouteNames.voiceCalls),
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.videocam_outlined, size: 18),
                            label: const Text('Video Call'),
                            onPressed: () => context.go(RouteNames.videoCalls),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Overview Metrics Row
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _statCard(
                        theme,
                        icon: Icons.mark_chat_unread_outlined,
                        color: AppColors.primary,
                        label: 'Unread Messages',
                        value: '$unreadTotal',
                      ),
                      _statCard(
                        theme,
                        icon: Icons.circle,
                        color: AppColors.success,
                        label: 'Online Users',
                        value: '${onlineUsers.length}',
                      ),
                      _statCard(
                        theme,
                        icon: Icons.groups_outlined,
                        color: AppColors.secondaryDark,
                        label: 'Active Groups',
                        value: '${activeGroups.length}',
                      ),
                      _statCard(
                        theme,
                        icon: Icons.forum_outlined,
                        color: Colors.indigo,
                        label: 'Recent Conversations',
                        value: '${convs.length}',
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Online & Available Contacts Strip
                  Row(
                    children: [
                      const Icon(Icons.people_alt_outlined, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        'Available Contacts & Online Users',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () => context.go(RouteNames.contacts),
                        child: const Text('Contacts & Sync'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (users.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('No other registered members found yet.'),
                      ),
                    )
                  else
                    SizedBox(
                      height: 132,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: users.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (context, idx) {
                          final user = users[idx];
                          final presence = presenceMap[user.id];
                          return _contactQuickCard(
                            context,
                            ref,
                            theme,
                            user,
                            presence,
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 24),

                  // Two-Column Body on Wide Screens
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 820;
                      final recentWidget = _buildRecentConversationsSection(
                        context,
                        theme,
                        convs,
                        presenceMap,
                      );
                      final rightWidget = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildGroupsSection(context, theme, activeGroups),
                          const SizedBox(height: 20),
                          _buildRecentActivitySection(
                            context,
                            theme,
                            notifs.take(6).toList(),
                          ),
                        ],
                      );

                      if (isWide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 3, child: recentWidget),
                            const SizedBox(width: 20),
                            Expanded(flex: 2, child: rightWidget),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          recentWidget,
                          const SizedBox(height: 20),
                          rightWidget,
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statCard(
    ThemeData theme, {
    required IconData icon,
    required Color color,
    required String label,
    required String value,
  }) {
    return SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: color.withValues(alpha: 0.14),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Text(label, style: theme.textTheme.bodySmall),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _contactQuickCard(
    BuildContext context,
    WidgetRef ref,
    ThemeData theme,
    UserProfile user,
    UserPresence? presence,
  ) {
    final isOnline = presence?.isOnline ?? false;
    return SizedBox(
      width: 185,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Stack(
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Text(
                          user.displayName.isNotEmpty
                              ? user.displayName[0].toUpperCase()
                              : 'U',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: isOnline ? AppColors.success : Colors.grey,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.surface,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          isOnline ? 'Online' : user.publicId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: isOnline
                                ? AppColors.success
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 18,
                    ),
                    tooltip: 'Message',
                    onPressed: () async {
                      final convId = await ref
                          .read(chatRepositoryProvider)
                          .startDirectChat(user.id);
                      if (convId != null && context.mounted) {
                        unawaited(context.push('/chat/$convId'));
                      }
                    },
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.call_outlined, size: 18),
                    tooltip: 'Voice Call',
                    onPressed: () async {
                      final callId = await ref
                          .read(callsRepositoryProvider)
                          .startCall(
                            callType: 'voice',
                            participantIds: [user.id],
                            title: user.displayName,
                          );
                      if (callId != null && context.mounted) {
                        context.go('${RouteNames.voiceCalls}?callId=$callId');
                      }
                    },
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.videocam_outlined, size: 18),
                    tooltip: 'Video Call',
                    onPressed: () async {
                      final callId = await ref
                          .read(callsRepositoryProvider)
                          .startCall(
                            callType: 'video',
                            participantIds: [user.id],
                            title: user.displayName,
                          );
                      if (callId != null && context.mounted) {
                        context.go('${RouteNames.videoCalls}?callId=$callId');
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecentConversationsSection(
    BuildContext context,
    ThemeData theme,
    List<Conversation> convs,
    Map<String, UserPresence> presenceMap,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Recent Conversations',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => context.go(RouteNames.chat),
                  child: const Text('Open Full Chat'),
                ),
              ],
            ),
            const Divider(),
            if (convs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: Text(
                    'No conversations yet. Select a contact above to chat.',
                  ),
                ),
              )
            else
              ...convs.take(8).map((c) {
                final isOnline =
                    c.otherUserId != null &&
                    (presenceMap[c.otherUserId]?.isOnline ?? false);
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Stack(
                    children: [
                      CircleAvatar(
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          c.isGroup
                              ? Icons.group_rounded
                              : Icons.person_rounded,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      if (isOnline)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: AppColors.success,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.colorScheme.surface,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  title: Text(
                    c.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    c.lastMessageText ?? 'No messages yet',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (c.lastMessageAt != null)
                        Text(
                          DateFormat.jm().format(c.lastMessageAt!.toLocal()),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11,
                          ),
                        ),
                      if (c.unreadCount > 0) ...[
                        const SizedBox(height: 4),
                        Badge.count(count: c.unreadCount),
                      ],
                    ],
                  ),
                  onTap: () => context.push('/chat/${c.id}'),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupsSection(
    BuildContext context,
    ThemeData theme,
    List<Conversation> groups,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Active Groups',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.add_circle_outline_rounded),
                  tooltip: 'Create Group',
                  onPressed: () => context.push('/chat/create-group'),
                ),
              ],
            ),
            const Divider(),
            if (groups.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text('No group conversations yet.'),
              )
            else
              ...groups
                  .take(5)
                  .map(
                    (g) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        backgroundColor: theme.colorScheme.secondaryContainer,
                        child: const Icon(Icons.groups_rounded),
                      ),
                      title: Text(
                        g.title,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        g.lastMessageText ?? 'Group conversation',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: g.unreadCount > 0
                          ? Badge.count(count: g.unreadCount)
                          : null,
                      onTap: () => context.push('/chat/${g.id}'),
                    ),
                  ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecentActivitySection(
    BuildContext context,
    ThemeData theme,
    List<dynamic> notifs,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Recent Activity',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => context.go(RouteNames.notifications),
                  child: const Text('View All'),
                ),
              ],
            ),
            const Divider(),
            if (notifs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No recent activity yet.'),
              )
            else
              ...notifs.map(
                (n) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    n.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    n.body,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
