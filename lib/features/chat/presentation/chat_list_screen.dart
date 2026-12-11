import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/models/user_profile.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/error_view.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../../profile/data/profile_repository.dart';
import '../data/chat_repository.dart';
import '../data/presence_service.dart';
import '../models/conversation.dart';
import '../models/user_presence.dart';
import 'chat_conversation_screen.dart';
import 'widgets/chat_info_panel.dart';

/// Professional Telegram-inspired Chat Workspace:
/// - Desktop (`>= 1050px`): 3-panel layout (Conversations/Contacts | Active Chat | Contact/Group Info & Shared Media)
/// - Mobile/Tablet (`< 1050px`): Single-screen conversation list pushing `/chat/:id`
class ChatListScreen extends ConsumerStatefulWidget {
  const ChatListScreen({super.key});

  @override
  ConsumerState<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends ConsumerState<ChatListScreen> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _filterTab = 'all'; // 'all', 'unread', 'groups', 'contacts'
  String? _selectedConversationId;
  bool _showRightInfoPanel = true;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final convsAsync = ref.watch(conversationsListProvider);
    final usersAsync = ref.watch(allUsersProvider);
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final theme = Theme.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isThreePanel = constraints.maxWidth >= 1050;
        final isInfoVisible =
            constraints.maxWidth >= 1280 && _showRightInfoPanel;

        if (!isThreePanel) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('Messages & Groups'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.group_add_outlined),
                  tooltip: 'Create Group',
                  onPressed: () => context.push('/chat/create-group'),
                ),
                IconButton(
                  icon: const Icon(Icons.person_search_rounded),
                  tooltip: 'Find Users',
                  onPressed: () => context.push('/contacts/search'),
                ),
              ],
            ),
            body: _buildLeftPanel(
              context,
              theme,
              convsAsync,
              usersAsync,
              presenceMap,
              isDesktop: false,
            ),
          );
        }

        // Desktop 3-Panel Telegram-style Workspace
        final convs = convsAsync.valueOrNull ?? [];
        if (_selectedConversationId == null && convs.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _selectedConversationId == null) {
              setState(() => _selectedConversationId = convs.first.id);
            }
          });
        }

        final activeConv = convs
            .where((c) => c.id == _selectedConversationId)
            .firstOrNull;

        return Scaffold(
          body: Row(
            children: [
              // LEFT PANEL: Search, Filters, Conversations, Contacts
              Container(
                width: 340,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(right: BorderSide(color: theme.dividerColor)),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 10, 6),
                      child: Row(
                        children: [
                          Text(
                            'Chats',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.group_add_outlined),
                            tooltip: 'Create Group',
                            onPressed: () => context.push('/chat/create-group'),
                          ),
                          IconButton(
                            icon: const Icon(Icons.person_search_rounded),
                            tooltip: 'Find Registered Users',
                            onPressed: () => context.push('/contacts/search'),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: _buildLeftPanel(
                        context,
                        theme,
                        convsAsync,
                        usersAsync,
                        presenceMap,
                        isDesktop: true,
                      ),
                    ),
                  ],
                ),
              ),

              // CENTER PANEL: Active Conversation
              Expanded(
                child: _selectedConversationId != null
                    ? ChatConversationScreen(
                        conversationId: _selectedConversationId!,
                        embedded: true,
                        onToggleInfoPanel: () => setState(
                          () => _showRightInfoPanel = !_showRightInfoPanel,
                        ),
                      )
                    : Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 64,
                              color: theme.colorScheme.primary.withValues(
                                alpha: 0.4,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Select a conversation or start a new chat',
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              icon: const Icon(Icons.group_add_rounded),
                              label: const Text('Create Group'),
                              onPressed: () =>
                                  context.push('/chat/create-group'),
                            ),
                          ],
                        ),
                      ),
              ),

              // RIGHT PANEL: Contact / Group Info & Shared Media
              if (isInfoVisible && activeConv != null)
                Container(
                  width: 310,
                  decoration: BoxDecoration(
                    border: Border(left: BorderSide(color: theme.dividerColor)),
                  ),
                  child: ChatInfoPanel(
                    conversation: activeConv,
                    onUpdated: () {
                      ref.invalidate(conversationsListProvider);
                      if (_selectedConversationId != null) {
                        ref.invalidate(
                          conversationDetailsProvider(_selectedConversationId!),
                        );
                      }
                    },
                    onConversationDeleted: () {
                      setState(() => _selectedConversationId = null);
                      ref.invalidate(conversationsListProvider);
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLeftPanel(
    BuildContext context,
    ThemeData theme,
    AsyncValue<List<Conversation>> convsAsync,
    AsyncValue<List<UserProfile>> usersAsync,
    Map<String, UserPresence> presenceMap, {
    required bool isDesktop,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search chats or contacts...',
              prefixIcon: const Icon(Icons.search, size: 19),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 8,
              ),
            ),
            onChanged: (v) =>
                setState(() => _searchQuery = v.trim().toLowerCase()),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              _filterChip('All', 'all'),
              const SizedBox(width: 6),
              _filterChip('Unread', 'unread'),
              const SizedBox(width: 6),
              _filterChip('Groups', 'groups'),
              const SizedBox(width: 6),
              _filterChip('Contacts', 'contacts'),
            ],
          ),
        ),
        const SizedBox(height: 8),
        const Divider(height: 1),
        Expanded(
          child: _filterTab == 'contacts'
              ? _buildContactsDirectory(
                  context,
                  theme,
                  usersAsync,
                  presenceMap,
                  isDesktop: isDesktop,
                )
              : convsAsync.when(
                  loading: () =>
                      const LoadingIndicator(message: 'Loading chats...'),
                  error: (err, _) => ErrorView(
                    message: 'Unable to load conversations',
                    technicalDetails: err.toString(),
                    onRetry: () => ref.invalidate(conversationsListProvider),
                  ),
                  data: (convs) {
                    final filtered = convs.where((c) {
                      if (_filterTab == 'unread' && c.unreadCount <= 0) {
                        return false;
                      }
                      if (_filterTab == 'groups' && !c.isGroup) return false;
                      if (_searchQuery.isNotEmpty &&
                          !c.title.toLowerCase().contains(_searchQuery)) {
                        return false;
                      }
                      return true;
                    }).toList();

                    return ListView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      children: [
                        if (filtered.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(20),
                            child: Center(
                              child: Text(
                                _searchQuery.isNotEmpty
                                    ? 'No matching conversations.'
                                    : 'No conversations here yet.',
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          )
                        else
                          ...filtered.map(
                            (conv) => _buildConversationTile(
                              context,
                              theme,
                              conv,
                              presenceMap,
                              isDesktop: isDesktop,
                            ),
                          ),
                        if (_filterTab == 'all') ...[
                          const Divider(height: 24),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              'Registered Users',
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          _buildInlineUsers(
                            context,
                            theme,
                            usersAsync,
                            presenceMap,
                            isDesktop: isDesktop,
                          ),
                        ],
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _filterChip(String label, String key) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: _filterTab == key,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filterTab = key),
    );
  }

  Widget _buildConversationTile(
    BuildContext context,
    ThemeData theme,
    Conversation conv,
    Map<String, UserPresence> presenceMap, {
    required bool isDesktop,
  }) {
    final isSelected = isDesktop && _selectedConversationId == conv.id;
    final isOnline =
        conv.otherUserId != null &&
        (presenceMap[conv.otherUserId]?.isOnline ?? false);
    final timeStr = conv.lastMessageAt != null
        ? DateFormat.jm().format(conv.lastMessageAt!.toLocal())
        : '';

    return Card(
      elevation: 0,
      color: isSelected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.6)
          : null,
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        leading: Stack(
          children: [
            CircleAvatar(
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(
                conv.type == 'community'
                    ? Icons.hub_rounded
                    : (conv.type == 'group'
                          ? Icons.groups_rounded
                          : Icons.person_rounded),
                color: theme.colorScheme.primary,
              ),
            ),
            if (isOnline)
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: 11,
                  height: 11,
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
          conv.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        subtitle: Text(
          conv.lastMessageText ?? 'No messages yet',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12.5),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (timeStr.isNotEmpty)
              Text(
                timeStr,
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 10.5),
              ),
            if (conv.unreadCount > 0) ...[
              const SizedBox(height: 4),
              Badge.count(count: conv.unreadCount),
            ],
          ],
        ),
        onTap: () {
          if (isDesktop) {
            setState(() => _selectedConversationId = conv.id);
          } else {
            context.push('/chat/${conv.id}');
          }
        },
      ),
    );
  }

  Widget _buildContactsDirectory(
    BuildContext context,
    ThemeData theme,
    AsyncValue<List<UserProfile>> usersAsync,
    Map<String, UserPresence> presenceMap, {
    required bool isDesktop,
  }) {
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        _buildInlineUsers(
          context,
          theme,
          usersAsync,
          presenceMap,
          isDesktop: isDesktop,
        ),
      ],
    );
  }

  Widget _buildInlineUsers(
    BuildContext context,
    ThemeData theme,
    AsyncValue<List<UserProfile>> usersAsync,
    Map<String, UserPresence> presenceMap, {
    required bool isDesktop,
  }) {
    return usersAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: CircularProgressIndicator(),
        ),
      ),
      error: (err, _) => Text('Unable to load users: $err'),
      data: (users) {
        final filtered = _searchQuery.isEmpty
            ? users
            : users
                  .where(
                    (u) =>
                        u.displayName.toLowerCase().contains(_searchQuery) ||
                        u.publicId.toLowerCase().contains(_searchQuery),
                  )
                  .toList();

        if (filtered.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No registered users found.'),
          );
        }

        return Column(
          children: filtered.map((u) {
            final isOnline = presenceMap[u.id]?.isOnline ?? false;
            return ListTile(
              dense: true,
              leading: Stack(
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Text(
                      u.displayName.isNotEmpty
                          ? u.displayName[0].toUpperCase()
                          : 'U',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  if (isOnline)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 9,
                        height: 9,
                        decoration: const BoxDecoration(
                          color: AppColors.success,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              title: Text(
                u.displayName,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(isOnline ? 'Online • ${u.publicId}' : u.publicId),
              trailing: FilledButton.tonal(
                onPressed: () => _openDirectChat(u.id, isDesktop),
                child: const Text('Chat'),
              ),
              onTap: () => _openDirectChat(u.id, isDesktop),
            );
          }).toList(),
        );
      },
    );
  }

  Future<void> _openDirectChat(String userId, bool isDesktop) async {
    final convId = await ref
        .read(chatRepositoryProvider)
        .startDirectChat(userId);
    if (convId == null || !mounted) return;
    ref.invalidate(conversationsListProvider);
    if (isDesktop) {
      setState(() => _selectedConversationId = convId);
    } else {
      unawaited(context.push('/chat/$convId'));
    }
  }
}
