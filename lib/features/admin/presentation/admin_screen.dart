import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/theme/app_colors.dart';
import '../../calls/data/calls_repository.dart';
import '../../calls/models/call_session.dart';
import '../../chat/data/chat_repository.dart';
import '../../chat/data/presence_service.dart';
import '../../rbac/data/rbac_repository.dart';

final adminDashboardStatsProvider = FutureProvider<Map<String, int>>((
  ref,
) async {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  if (client == null) {
    return {
      'users': 0,
      'banned': 0,
      'posts': 0,
      'groups': 0,
      'calls': 0,
      'openReports': 0,
    };
  }

  Future<int> safeCount(String table, {String? eqCol, dynamic eqVal}) async {
    try {
      var q = client.from(table).select('id');
      if (eqCol != null) {
        q = q.eq(eqCol, eqVal);
      }
      final rows = await q.limit(1000);
      return (rows as List).length;
    } catch (_) {
      return 0;
    }
  }

  final results = await Future.wait([
    safeCount('profiles'),
    safeCount('profiles', eqCol: 'is_banned', eqVal: true),
    safeCount('posts'),
    safeCount('conversations', eqCol: 'type', eqVal: 'group'),
    safeCount('call_sessions'),
    safeCount('reports', eqCol: 'status', eqVal: 'open'),
  ]);

  return {
    'users': results[0],
    'banned': results[1],
    'posts': results[2],
    'groups': results[3],
    'calls': results[4],
    'openReports': results[5],
  };
});

final adminAllGroupsProvider = FutureProvider<List<Map<String, dynamic>>>((
  ref,
) async {
  final client = isSupabaseInitialized
      ? ref.watch(supabaseClientProvider)
      : null;
  if (client == null) return [];
  try {
    final rows = await client
        .from('conversations')
        .select('*')
        .inFilter('type', ['group', 'community'])
        .order('created_at', ascending: false)
        .limit(50);
    return List<Map<String, dynamic>>.from(rows as List);
  } catch (_) {
    return [];
  }
});

class AdminScreen extends ConsumerStatefulWidget {
  const AdminScreen({super.key});

  @override
  ConsumerState<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends ConsumerState<AdminScreen> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final perms = ref.watch(myPermissionsProvider).valueOrNull ?? [];

    final canManageRoles = perms.contains('roles.manage');
    final canViewUsers = perms.contains('users.view');
    final canViewAudit = perms.contains('audit.view');
    final canReviewReports = perms.contains('reports.review');
    final canManageMedia = perms.contains('blog.edit_any') || canManageRoles;
    final canManageCommunity =
        perms.contains('community.manage') || canManageRoles;

    if (!canManageRoles &&
        !canViewUsers &&
        !canViewAudit &&
        !canReviewReports &&
        !canManageMedia &&
        !canManageCommunity) {
      return Scaffold(
        appBar: AppBar(title: const Text('Admin Panel')),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: theme.colorScheme.outlineVariant),
              ),
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer.withAlpha(51),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.shield_outlined,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Administrative Access Required',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Your account currently has standard member privileges. Administrative tools are restricted to Superadmin and Admin roles.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Check / Refresh Permissions'),
                      onPressed: () => ref.invalidate(myPermissionsProvider),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final stats = ref.watch(adminDashboardStatsProvider).valueOrNull ?? {};
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final onlineCount = presenceMap.values.where((p) => p.isOnline).length;

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Admin Control Center'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'Refresh all metrics',
              onPressed: () {
                ref.invalidate(adminDashboardStatsProvider);
                ref.invalidate(adminAllGroupsProvider);
                ref.invalidate(callHistoryProvider(null));
                ref.invalidate(myPermissionsProvider);
              },
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.dashboard_outlined), text: 'Control Hub'),
              Tab(icon: Icon(Icons.groups_outlined), text: 'Groups & Channels'),
              Tab(icon: Icon(Icons.call_outlined), text: 'Calls Monitor'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            // TAB 1: Full Control Hub (Metrics + All Management Modules)
            ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Live Platform KPI Grid
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _kpiTile(
                      theme,
                      icon: Icons.people_alt_outlined,
                      color: AppColors.primary,
                      label: 'Total Users',
                      value: '${stats['users'] ?? 0}',
                    ),
                    _kpiTile(
                      theme,
                      icon: Icons.circle,
                      color: AppColors.success,
                      label: 'Online Now',
                      value: '$onlineCount',
                    ),
                    _kpiTile(
                      theme,
                      icon: Icons.article_outlined,
                      color: Colors.indigo,
                      label: 'Blog Posts',
                      value: '${stats['posts'] ?? 0}',
                    ),
                    _kpiTile(
                      theme,
                      icon: Icons.groups_outlined,
                      color: AppColors.secondaryDark,
                      label: 'Groups',
                      value: '${stats['groups'] ?? 0}',
                    ),
                    _kpiTile(
                      theme,
                      icon: Icons.call_outlined,
                      color: Colors.teal,
                      label: 'Total Calls',
                      value: '${stats['calls'] ?? 0}',
                    ),
                    _kpiTile(
                      theme,
                      icon: Icons.flag_outlined,
                      color: Colors.redAccent,
                      label: 'Open Reports',
                      value: '${stats['openReports'] ?? 0}',
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                Text(
                  'Users, Security & Governance',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                if (canViewUsers)
                  _adminTile(
                    theme,
                    icon: Icons.people_alt_outlined,
                    color: theme.colorScheme.primaryContainer,
                    title: 'User Management',
                    subtitle: 'View registered users, assign/revoke roles, and ban or unban accounts',
                    onTap: () => context.push('/admin/users'),
                  ),
                if (canManageRoles)
                  _adminTile(
                    theme,
                    icon: Icons.security_outlined,
                    color: theme.colorScheme.secondaryContainer,
                    title: 'Roles & Permissions',
                    subtitle: 'Inspect dynamic RBAC roles, permission sets, and system roles',
                    onTap: () => context.push('/admin/roles'),
                  ),
                if (canReviewReports)
                  _adminTile(
                    theme,
                    icon: Icons.gavel_rounded,
                    color: Colors.amber.withValues(alpha: 0.25),
                    title: 'Moderation Reports',
                    subtitle: 'Review flagged messages, posts, and comments and take action',
                    onTap: () => context.push('/admin/reports'),
                  ),
                if (canViewAudit)
                  _adminTile(
                    theme,
                    icon: Icons.history_rounded,
                    color: Colors.blueGrey.withValues(alpha: 0.2),
                    title: 'Audit Logs',
                    subtitle: 'Track security events, role changes, and administrative actions',
                    onTap: () => context.push('/admin/audit'),
                  ),

                const SizedBox(height: 16),
                Text(
                  'Content, Blog & Media',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                if (canManageMedia) ...[
                  _adminTile(
                    theme,
                    icon: Icons.edit_note_rounded,
                    color: AppColors.mintContainer,
                    title: 'Create New Blog Article',
                    subtitle: 'Publish text, multi-image gallery, audio, or scheduled posts',
                    onTap: () => context.push('/blog/create'),
                  ),
                  _adminTile(
                    theme,
                    icon: Icons.article_outlined,
                    color: theme.colorScheme.primaryContainer,
                    title: 'Articles & Content Manager',
                    subtitle: 'Manage all posts, drafts, scheduled articles, and pinning',
                    onTap: () => context.push('/admin/posts'),
                  ),
                  _adminTile(
                    theme,
                    icon: Icons.perm_media_outlined,
                    color: theme.colorScheme.tertiaryContainer,
                    title: 'Media Manager',
                    subtitle: 'Inspect storage assets, replace files, and clean up orphaned media',
                    onTap: () => context.push('/admin/media'),
                  ),
                  _adminTile(
                    theme,
                    icon: Icons.category_outlined,
                    color: theme.colorScheme.primaryContainer,
                    title: 'Categories & Tags',
                    subtitle: 'Create, rename, merge, and safely delete blog categories and tags',
                    onTap: () => context.push('/admin/taxonomies'),
                  ),
                ],
              ],
            ),

            // TAB 2: Groups & Community Channels Control
            _buildGroupsManagementTab(theme),

            // TAB 3: Calls Monitor
            _buildCallsMonitorTab(theme),
          ],
        ),
      ),
    );
  }

  Widget _kpiTile(
    ThemeData theme, {
    required IconData icon,
    required Color color,
    required String label,
    required String value,
  }) {
    return SizedBox(
      width: 175,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: color.withValues(alpha: 0.14),
                child: Icon(icon, color: color, size: 18),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    style: theme.textTheme.titleMedium?.copyWith(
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

  Widget _adminTile(
    ThemeData theme, {
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color,
          child: Icon(icon, color: theme.colorScheme.primary),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
        onTap: onTap,
      ),
    );
  }

  Widget _buildGroupsManagementTab(ThemeData theme) {
    final groupsAsync = ref.watch(adminAllGroupsProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'All Groups & Community Channels',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New Group / Channel'),
                onPressed: () => context.push('/chat/create-group'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: groupsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Error: $e')),
            data: (groups) {
              if (groups.isEmpty) {
                return const Center(
                  child: Text('No groups or community channels created yet.'),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: groups.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, idx) {
                  final g = groups[idx];
                  final id = g['id'] as String;
                  final title = g['title'] as String? ?? 'Group';
                  final type = g['type'] as String? ?? 'group';
                  final announceOnly =
                      g['is_announcement_only'] as bool? ?? false;

                  return Card(
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          type == 'community'
                              ? Icons.hub_rounded
                              : Icons.groups_rounded,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      title: Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        '${type.toUpperCase()} • ${announceOnly ? 'Admins-only' : 'Open messaging'}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Open chat',
                            icon: const Icon(Icons.open_in_new_rounded),
                            onPressed: () => context.push('/chat/$id'),
                          ),
                          IconButton(
                            tooltip: 'Delete group',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.redAccent,
                            ),
                            onPressed: () async {
                              await ref
                                  .read(chatRepositoryProvider)
                                  .deleteGroup(id);
                              ref.invalidate(adminAllGroupsProvider);
                              ref.invalidate(adminDashboardStatsProvider);
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCallsMonitorTab(ThemeData theme) {
    final callsAsync = ref.watch(callHistoryProvider(null));
    return callsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Unable to load calls: $e')),
      data: (List<CallSession> calls) {
        if (calls.isEmpty) {
          return const Center(child: Text('No call sessions recorded yet.'));
        }
        return ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: calls.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (_, idx) {
            final c = calls[idx];
            final isActive = c.status == 'ringing' || c.status == 'active';
            return Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: isActive
                      ? AppColors.success.withValues(alpha: 0.16)
                      : theme.colorScheme.primaryContainer,
                  child: Icon(
                    c.callType == 'video'
                        ? Icons.videocam_rounded
                        : c.callType == 'group'
                        ? Icons.groups_rounded
                        : Icons.call_rounded,
                    color: isActive
                        ? AppColors.success
                        : theme.colorScheme.primary,
                  ),
                ),
                title: Text(
                  c.title ?? c.initiatorName ?? '${c.callType} Call',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${c.callType.toUpperCase()} • ${c.status.toUpperCase()} • ${c.participants.length} participants • ${DateFormat.MMMd().add_jm().format(c.startedAt.toLocal())}',
                ),
                trailing: isActive
                    ? FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () async {
                          await ref
                              .read(callsRepositoryProvider)
                              .endCall(c.id, endForAll: true);
                          ref.invalidate(callHistoryProvider(null));
                        },
                        child: const Text('Force End'),
                      )
                    : null,
              ),
            );
          },
        );
      },
    );
  }
}
