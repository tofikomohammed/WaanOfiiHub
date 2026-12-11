import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/auth/data/auth_repository.dart';
import '../../features/calls/presentation/widgets/incoming_call_overlay.dart';
import '../../features/chat/data/chat_repository.dart';
import '../../features/chat/data/presence_service.dart';
import '../../features/notifications/data/notifications_repository.dart';
import '../../features/profile/data/profile_repository.dart';
import '../../features/rbac/data/rbac_repository.dart';
import '../router/route_names.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

/// Responsive application shell with:
/// - Top header utility bar (Brand, Admin/About/Profile, Saved, Notifications, Theme)
/// - Bottom navigation bar (Home, Blog, Chat, Communication, Calls dropdown)
class AppShell extends ConsumerStatefulWidget {
  final Widget child;

  const AppShell({super.key, required this.child});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(presenceServiceProvider).startHeartbeat();
    });
  }

  String _currentPath(BuildContext context) {
    return GoRouterState.of(context).uri.path;
  }

  bool _hasAdminAccess(List<String> perms) {
    return perms.contains('roles.manage') ||
        perms.contains('users.view') ||
        perms.contains('audit.view') ||
        perms.contains('reports.review') ||
        perms.contains('blog.edit_any') ||
        perms.contains('community.manage');
  }

  @override
  Widget build(BuildContext context) {
    final path = _currentPath(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final profile = ref.watch(currentProfileProvider).valueOrNull;
    final authUser = ref.watch(authRepositoryProvider).currentUser;
    final perms = ref.watch(myPermissionsProvider).valueOrNull ?? [];
    final isAdmin = _hasAdminAccess(perms);
    final unreadChatCount = ref.watch(totalUnreadMessagesProvider);
    final unreadNotifCount = ref.watch(unreadNotificationsCountProvider);

    final displayName =
        profile?.displayName ??
        authUser?.userMetadata?['display_name'] as String? ??
        authUser?.email?.split('@').first ??
        'Member';

    final initials = displayName.trim().isNotEmpty
        ? displayName
              .trim()
              .split(RegExp(r'\s+'))
              .take(2)
              .map((e) => e[0].toUpperCase())
              .join()
        : 'W';

    final isCallsActive = path.startsWith('/calls');

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompactMobile = constraints.maxWidth < 720;

        return Scaffold(
          key: _scaffoldKey,
          backgroundColor: isDark
              ? AppColors.darkBackground
              : AppColors.lightBackground,
          drawer: isCompactMobile
              ? _buildMobileDrawer(
                  context,
                  path: path,
                  isAdmin: isAdmin,
                  displayName: displayName,
                  publicId: profile?.publicId ?? '',
                  initials: initials,
                  unreadChatCount: unreadChatCount,
                  unreadNotifCount: unreadNotifCount,
                  isDark: isDark,
                )
              : null,
          body: Column(
            children: [
              // 1. TOP HEADER BAR (Brand + Top-left Admin/About/Profile + Right Actions)
              Container(
                padding: EdgeInsets.only(
                  top: MediaQuery.of(context).padding.top + 8,
                  bottom: 8,
                  left: 14,
                  right: 14,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    if (isCompactMobile)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.menu_rounded,
                          color: Colors.white,
                        ),
                        onPressed: () =>
                            _scaffoldKey.currentState?.openDrawer(),
                      ),

                    // Top-left Circle "W" (Admin Dashboard) + Brand
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => context.go(RouteNames.admin),
                          customBorder: const CircleBorder(),
                          child: Tooltip(
                            message: 'Admin Dashboard',
                            child: Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.accentAmber,
                                  width: 1.5,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.2),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Image.asset(
                                'assets/icons/app_icon.png',
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => context.go(RouteNames.home),
                          borderRadius: BorderRadius.circular(8),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 4,
                            ),
                            child: Text(
                              'WAAN-OFIIHUB',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 13.5,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),

                    if (!isCompactMobile) ...[
                      const SizedBox(width: 14),
                      // Top-left Header Utility Options: Admin (authorized), About, Profile
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isAdmin)
                              _utilityHeaderBtn(
                                label: 'Admin',
                                icon: Icons.shield_outlined,
                                isActive: path.startsWith(RouteNames.admin),
                                onTap: () => context.go(RouteNames.admin),
                              ),
                            _utilityHeaderBtn(
                              label: 'About',
                              icon: Icons.info_outline_rounded,
                              isActive: path == RouteNames.about,
                              onTap: () => context.go(RouteNames.about),
                            ),
                            _utilityHeaderBtn(
                              label: 'Profile',
                              icon: Icons.person_outline_rounded,
                              isActive: path.startsWith(RouteNames.profile),
                              onTap: () => context.go(RouteNames.profile),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const Spacer(),

                    // Right Actions
                    if (!isCompactMobile)
                      IconButton(
                        tooltip: 'Saved posts',
                        icon: Icon(
                          Icons.bookmark_border_rounded,
                          color: path.startsWith('/blog/bookmarks')
                              ? AppColors.accentAmber
                              : Colors.white,
                        ),
                        onPressed: () => context.push('/blog/bookmarks'),
                      ),
                    IconButton(
                      tooltip: 'Notifications',
                      icon: Badge(
                        isLabelVisible: unreadNotifCount > 0,
                        label: Text('$unreadNotifCount'),
                        backgroundColor: AppColors.accentAmber,
                        textColor: Colors.black,
                        child: Icon(
                          Icons.notifications_none_rounded,
                          color: path == RouteNames.notifications
                              ? AppColors.accentAmber
                              : Colors.white,
                        ),
                      ),
                      onPressed: () => context.go(RouteNames.notifications),
                    ),
                    if (!isCompactMobile)
                      IconButton(
                        tooltip: isDark ? 'Light Theme' : 'Dark Theme',
                        icon: Icon(
                          isDark
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          color: Colors.white,
                        ),
                        onPressed: () =>
                            ref.read(themeModeProvider.notifier).toggleTheme(),
                      ),
                    const SizedBox(width: 4),
                    InkWell(
                      onTap: () => context.go(RouteNames.profile),
                      borderRadius: BorderRadius.circular(20),
                      child: Tooltip(
                        message: '$displayName (${profile?.publicId ?? ''})',
                        child: CircleAvatar(
                          radius: 16,
                          backgroundColor: AppColors.accentAmber,
                          child: Text(
                            initials,
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 11.5,
                              color: Color(0xFF1E1E1E),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Global Incoming Call Banner
              const IncomingCallOverlay(),

              // 2. MAIN PAGE CONTENT
              Expanded(child: widget.child),

              // 3. BOTTOM HORIZONTAL NAVIGATION BAR (Home, Blog, Chat, Communication, Calls)
              Container(
                width: double.infinity,
                padding: EdgeInsets.only(
                  top: 8,
                  bottom: MediaQuery.of(context).padding.bottom + 8,
                  left: 12,
                  right: 12,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.16),
                      blurRadius: 12,
                      offset: const Offset(0, -3),
                    ),
                  ],
                ),
                child: Center(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _bottomNavItem(
                          label: 'Home',
                          icon: Icons.home_outlined,
                          selectedIcon: Icons.home_rounded,
                          isActive: path == RouteNames.home || path == '/',
                          compact: isCompactMobile,
                          onTap: () => context.go(RouteNames.home),
                        ),
                        const SizedBox(width: 8),
                        _bottomNavItem(
                          label: 'Blog',
                          icon: Icons.article_outlined,
                          selectedIcon: Icons.article_rounded,
                          isActive:
                              path.startsWith(RouteNames.blog) &&
                              !path.startsWith('/blog/bookmarks'),
                          compact: isCompactMobile,
                          onTap: () => context.go(RouteNames.blog),
                        ),
                        const SizedBox(width: 8),
                        _bottomNavItem(
                          label: 'Chat',
                          icon: Icons.chat_bubble_outline_rounded,
                          selectedIcon: Icons.chat_bubble_rounded,
                          badgeCount: unreadChatCount,
                          isActive: path.startsWith(RouteNames.chat),
                          compact: isCompactMobile,
                          onTap: () => context.go(RouteNames.chat),
                        ),
                        const SizedBox(width: 8),
                        _bottomNavItem(
                          label: isCompactMobile ? 'Hub' : 'Communication',
                          icon: Icons.hub_outlined,
                          selectedIcon: Icons.hub_rounded,
                          isActive: path == RouteNames.communication,
                          compact: isCompactMobile,
                          onTap: () => context.go(RouteNames.communication),
                        ),
                        const SizedBox(width: 8),
                        PopupMenuButton<String>(
                          tooltip: 'Calls Menu',
                          position: PopupMenuPosition.over,
                          offset: const Offset(0, -160),
                          onSelected: (route) => context.go(route),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: RouteNames.voiceCalls,
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.call_rounded),
                                title: Text('Voice Calls'),
                              ),
                            ),
                            PopupMenuItem(
                              value: RouteNames.videoCalls,
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.videocam_rounded),
                                title: Text('Video Calls'),
                              ),
                            ),
                            PopupMenuItem(
                              value: RouteNames.groupCalls,
                              child: ListTile(
                                dense: true,
                                leading: Icon(Icons.groups_rounded),
                                title: Text('Group Calls'),
                              ),
                            ),
                          ],
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isCompactMobile ? 10 : 16,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isCallsActive
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isCallsActive
                                      ? Icons.call_rounded
                                      : Icons.call_outlined,
                                  size: 18,
                                  color: isCallsActive
                                      ? AppColors.primary
                                      : Colors.white,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Calls',
                                  style: TextStyle(
                                    color: isCallsActive
                                        ? AppColors.primary
                                        : Colors.white,
                                    fontWeight: isCallsActive
                                        ? FontWeight.bold
                                        : FontWeight.w500,
                                    fontSize: isCompactMobile ? 12.5 : 13.5,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(
                                  Icons.arrow_drop_up_rounded,
                                  size: 18,
                                  color: isCallsActive
                                      ? AppColors.primary
                                      : AppColors.sidebarItemText,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _utilityHeaderBtn({
    required String label,
    required IconData icon,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: isActive ? AppColors.accentAmber : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: isActive ? Colors.black : AppColors.sidebarItemText,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: isActive ? Colors.black : Colors.white,
                fontSize: 12,
                fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomNavItem({
    required String label,
    required IconData icon,
    required IconData selectedIcon,
    required bool isActive,
    required bool compact,
    required VoidCallback onTap,
    int badgeCount = 0,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 16,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          color: isActive ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isActive ? selectedIcon : icon,
              size: 18,
              color: isActive ? AppColors.primary : AppColors.sidebarItemText,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: isActive ? AppColors.primary : Colors.white,
                fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                fontSize: compact ? 12.5 : 13.5,
              ),
            ),
            if (badgeCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.accentAmber,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$badgeCount',
                  style: const TextStyle(
                    color: Colors.black,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMobileDrawer(
    BuildContext context, {
    required String path,
    required bool isAdmin,
    required String displayName,
    required String publicId,
    required String initials,
    required int unreadChatCount,
    required int unreadNotifCount,
    required bool isDark,
  }) {
    void go(String route) {
      Navigator.of(context).pop();
      context.go(route);
    }

    return Drawer(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          UserAccountsDrawerHeader(
            decoration: const BoxDecoration(color: AppColors.primary),
            currentAccountPicture: CircleAvatar(
              backgroundColor: AppColors.accentAmber,
              child: Text(
                initials,
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  color: Colors.black,
                ),
              ),
            ),
            accountName: Text(displayName),
            accountEmail: Text(publicId),
          ),
          ListTile(
            leading: const Icon(Icons.home_outlined),
            title: const Text('Home'),
            selected: path == RouteNames.home,
            onTap: () => go(RouteNames.home),
          ),
          ListTile(
            leading: const Icon(Icons.article_outlined),
            title: const Text('Blog'),
            selected: path.startsWith(RouteNames.blog),
            onTap: () => go(RouteNames.blog),
          ),
          ListTile(
            leading: const Icon(Icons.chat_bubble_outline_rounded),
            title: const Text('Chat'),
            trailing: unreadChatCount > 0
                ? Badge.count(count: unreadChatCount)
                : null,
            selected: path.startsWith(RouteNames.chat),
            onTap: () => go(RouteNames.chat),
          ),
          ListTile(
            leading: const Icon(Icons.hub_outlined),
            title: const Text('Communication Center'),
            selected: path == RouteNames.communication,
            onTap: () => go(RouteNames.communication),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.call_outlined),
            title: const Text('Voice Calls'),
            selected: path == RouteNames.voiceCalls,
            onTap: () => go(RouteNames.voiceCalls),
          ),
          ListTile(
            leading: const Icon(Icons.videocam_outlined),
            title: const Text('Video Calls'),
            selected: path == RouteNames.videoCalls,
            onTap: () => go(RouteNames.videoCalls),
          ),
          ListTile(
            leading: const Icon(Icons.groups_outlined),
            title: const Text('Group Calls'),
            selected: path == RouteNames.groupCalls,
            onTap: () => go(RouteNames.groupCalls),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.notifications_none_rounded),
            title: const Text('Notifications'),
            trailing: unreadNotifCount > 0
                ? Badge.count(count: unreadNotifCount)
                : null,
            selected: path == RouteNames.notifications,
            onTap: () => go(RouteNames.notifications),
          ),
          ListTile(
            leading: const Icon(Icons.bookmark_border_rounded),
            title: const Text('Saved Posts'),
            onTap: () {
              Navigator.of(context).pop();
              context.push('/blog/bookmarks');
            },
          ),
          ListTile(
            leading: const Icon(Icons.contacts_outlined),
            title: const Text('Contacts & Sync'),
            onTap: () => go(RouteNames.contacts),
          ),
          ListTile(
            leading: const Icon(Icons.person_outline_rounded),
            title: const Text('Profile'),
            onTap: () => go(RouteNames.profile),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: const Text('About'),
            onTap: () => go(RouteNames.about),
          ),
          if (isAdmin)
            ListTile(
              leading: const Icon(Icons.shield_outlined),
              title: const Text('Admin Dashboard'),
              onTap: () => go(RouteNames.admin),
            ),
          const Divider(),
          SwitchListTile(
            secondary: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
            title: Text(isDark ? 'Dark Theme' : 'Light Theme'),
            value: isDark,
            onChanged: (_) =>
                ref.read(themeModeProvider.notifier).toggleTheme(),
          ),
        ],
      ),
    );
  }
}
