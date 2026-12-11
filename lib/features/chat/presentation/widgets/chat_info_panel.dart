import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../calls/data/calls_repository.dart';
import '../../../profile/data/profile_repository.dart';
import '../../data/chat_repository.dart';
import '../../data/chat_storage_service.dart';
import '../../data/presence_service.dart';
import '../../models/chat_message.dart';
import '../../models/conversation.dart';
import '../../models/conversation_member.dart';

/// Right-hand info drawer / panel showing Contact or Group details,
/// group member management, shared images, and shared files/documents.
class ChatInfoPanel extends ConsumerStatefulWidget {
  final Conversation conversation;
  final VoidCallback? onConversationDeleted;
  final VoidCallback? onUpdated;

  const ChatInfoPanel({
    super.key,
    required this.conversation,
    this.onConversationDeleted,
    this.onUpdated,
  });

  @override
  ConsumerState<ChatInfoPanel> createState() => _ChatInfoPanelState();
}

class _ChatInfoPanelState extends ConsumerState<ChatInfoPanel> {
  int _mediaTab = 0; // 0 = Images, 1 = Files & Audio

  @override
  Widget build(BuildContext context) {
    final conv = widget.conversation;
    final repo = ref.watch(chatRepositoryProvider);
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final theme = Theme.of(context);
    final isAdminOrOwner = conv.myRole == 'owner' || conv.myRole == 'admin';

    final otherOnline =
        conv.otherUserId != null &&
        (presenceMap[conv.otherUserId]?.isOnline ?? false);

    return Container(
      color: theme.colorScheme.surface,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Header Card
          Column(
            children: [
              CircleAvatar(
                radius: 36,
                backgroundColor: theme.colorScheme.primaryContainer,
                backgroundImage:
                    conv.avatarUrl != null && conv.avatarUrl!.isNotEmpty
                    ? CachedNetworkImageProvider(conv.avatarUrl!)
                    : null,
                child: conv.avatarUrl == null || conv.avatarUrl!.isEmpty
                    ? Icon(
                        conv.isGroup
                            ? Icons.groups_rounded
                            : Icons.person_rounded,
                        size: 34,
                        color: theme.colorScheme.primary,
                      )
                    : null,
              ),
              const SizedBox(height: 10),
              Text(
                conv.title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              if (!conv.isGroup) ...[
                Text(
                  otherOnline
                      ? 'Online now'
                      : (conv.otherUserShowLastSeen &&
                                conv.otherUserLastSeen != null
                            ? 'Last seen ${DateFormat.MMMd().add_jm().format(conv.otherUserLastSeen!.toLocal())}'
                            : 'Offline'),
                  style: TextStyle(
                    fontSize: 12,
                    color: otherOnline
                        ? AppColors.success
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (conv.otherUserPublicId != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Chip(
                      label: Text(
                        conv.otherUserPublicId!,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ),
              ] else if (conv.description != null &&
                  conv.description!.isNotEmpty)
                Text(
                  conv.description!,
                  style: theme.textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
            ],
          ),
          const SizedBox(height: 14),

          // Quick Actions Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              if (!conv.isGroup && conv.otherUserId != null) ...[
                _quickAction(
                  icon: Icons.call_outlined,
                  label: 'Voice',
                  onTap: () async {
                    final callId = await ref
                        .read(callsRepositoryProvider)
                        .startCall(
                          callType: 'voice',
                          participantIds: [conv.otherUserId!],
                          conversationId: conv.id,
                          title: conv.title,
                        );
                    if (callId != null && context.mounted) {
                      context.go('${RouteNames.voiceCalls}?callId=$callId');
                    }
                  },
                ),
                _quickAction(
                  icon: Icons.videocam_outlined,
                  label: 'Video',
                  onTap: () async {
                    final callId = await ref
                        .read(callsRepositoryProvider)
                        .startCall(
                          callType: 'video',
                          participantIds: [conv.otherUserId!],
                          conversationId: conv.id,
                          title: conv.title,
                        );
                    if (callId != null && context.mounted) {
                      context.go('${RouteNames.videoCalls}?callId=$callId');
                    }
                  },
                ),
              ],
              _quickAction(
                icon: conv.isMuted
                    ? Icons.notifications_off_outlined
                    : Icons.notifications_none_rounded,
                label: conv.isMuted ? 'Unmute' : 'Mute',
                onTap: () async {
                  await repo.muteConversation(
                    conv.id,
                    conv.isMuted ? null : const Duration(hours: 8),
                  );
                  widget.onUpdated?.call();
                },
              ),
              if (conv.isGroup && isAdminOrOwner)
                _quickAction(
                  icon: Icons.edit_outlined,
                  label: 'Edit',
                  onTap: () => _showEditGroupDialog(context, conv),
                ),
            ],
          ),
          const Divider(height: 24),

          // Group Members Section
          if (conv.isGroup) ...[
            Row(
              children: [
                Text(
                  'Group Members',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                if (isAdminOrOwner)
                  TextButton.icon(
                    icon: const Icon(Icons.person_add_outlined, size: 16),
                    label: const Text('Add'),
                    onPressed: () => _showAddMemberDialog(context, conv),
                  ),
              ],
            ),
            FutureBuilder<List<ConversationMember>>(
              future: repo.getGroupMembers(conv.id),
              builder: (context, snapshot) {
                final members = snapshot.data ?? [];
                if (snapshot.connectionState == ConnectionState.waiting &&
                    members.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(12),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                return Column(
                  children: members.map((m) {
                    final online = presenceMap[m.userId]?.isOnline ?? false;
                    final isMe = m.userId == repo.currentUserId;
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Stack(
                        children: [
                          CircleAvatar(
                            radius: 16,
                            child: Text(
                              m.displayName.isNotEmpty
                                  ? m.displayName[0].toUpperCase()
                                  : 'M',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          if (online)
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: AppColors.success,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                      title: Text(
                        isMe ? '${m.displayName} (You)' : m.displayName,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        m.role.toUpperCase(),
                        style: const TextStyle(fontSize: 10.5),
                      ),
                      trailing: isAdminOrOwner && !isMe && m.role != 'owner'
                          ? PopupMenuButton<String>(
                              onSelected: (action) async {
                                if (action == 'toggle_admin') {
                                  await repo.manageGroupMember(
                                    conversationId: conv.id,
                                    targetUserId: m.userId,
                                    action: 'set_role',
                                    role: m.role == 'admin'
                                        ? 'member'
                                        : 'admin',
                                  );
                                } else if (action == 'remove') {
                                  await repo.manageGroupMember(
                                    conversationId: conv.id,
                                    targetUserId: m.userId,
                                    action: 'remove',
                                  );
                                }
                                if (mounted) setState(() {});
                              },
                              itemBuilder: (_) => [
                                if (conv.myRole == 'owner')
                                  PopupMenuItem(
                                    value: 'toggle_admin',
                                    child: Text(
                                      m.role == 'admin'
                                          ? 'Remove Admin'
                                          : 'Make Admin',
                                    ),
                                  ),
                                const PopupMenuItem(
                                  value: 'remove',
                                  child: Text('Remove from Group'),
                                ),
                              ],
                            )
                          : null,
                    );
                  }).toList(),
                );
              },
            ),
            const Divider(height: 24),
          ],

          // Shared Media & Files
          Text(
            'Shared Media & Files',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Images')),
              ButtonSegment(value: 1, label: Text('Files & Voice')),
            ],
            selected: {_mediaTab},
            onSelectionChanged: (s) => setState(() => _mediaTab = s.first),
          ),
          const SizedBox(height: 10),
          FutureBuilder<List<ChatMessage>>(
            future: repo.getSharedMedia(conv.id),
            builder: (context, snapshot) {
              final allMedia = snapshot.data ?? [];
              final items = _mediaTab == 0
                  ? allMedia.where((m) => m.type == 'image').toList()
                  : allMedia.where((m) => m.type != 'image').toList();

              if (items.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    _mediaTab == 0
                        ? 'No shared photos yet.'
                        : 'No shared files or voice notes yet.',
                    style: theme.textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                );
              }

              if (_mediaTab == 0) {
                final storage = ref.read(chatStorageServiceProvider);
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 6,
                    mainAxisSpacing: 6,
                  ),
                  itemCount: items.length,
                  itemBuilder: (_, idx) {
                    final m = items[idx];
                    return FutureBuilder<String>(
                      future: storage.getSignedUrl(m.mediaPath ?? ''),
                      builder: (_, urlSnap) {
                        final url = urlSnap.data ?? m.mediaPath ?? '';
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: CachedNetworkImage(
                            imageUrl: url,
                            fit: BoxFit.cover,
                          ),
                        );
                      },
                    );
                  },
                );
              }

              final storage = ref.read(chatStorageServiceProvider);
              return Column(
                children: items.map((m) {
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      m.type == 'audio'
                          ? Icons.mic_rounded
                          : Icons.insert_drive_file_outlined,
                    ),
                    title: Text(
                      m.attachmentName ?? m.body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.download_rounded, size: 18),
                      onPressed: () async {
                        final url = await storage.getSignedUrl(
                          m.mediaPath ?? '',
                        );
                        await launchUrl(
                          Uri.parse(url),
                          mode: LaunchMode.externalApplication,
                        );
                      },
                    ),
                  );
                }).toList(),
              );
            },
          ),
          const Divider(height: 28),

          // Danger / Privacy Actions
          if (!conv.isGroup && conv.otherUserId != null)
            FutureBuilder<bool>(
              future: repo.isUserBlocked(conv.otherUserId!),
              builder: (context, snap) {
                final isBlocked = snap.data ?? false;
                return OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  icon: Icon(
                    isBlocked ? Icons.lock_open_rounded : Icons.block_rounded,
                  ),
                  label: Text(isBlocked ? 'Unblock User' : 'Block User'),
                  onPressed: () async {
                    if (isBlocked) {
                      await repo.unblockUser(conv.otherUserId!);
                    } else {
                      await repo.blockUser(conv.otherUserId!);
                    }
                    if (mounted) setState(() {});
                  },
                );
              },
            ),
          if (conv.isGroup) ...[
            OutlinedButton.icon(
              icon: const Icon(Icons.exit_to_app_rounded),
              label: const Text('Leave Group'),
              onPressed: () async {
                final me = repo.currentUserId;
                if (me == null) return;
                await repo.manageGroupMember(
                  conversationId: conv.id,
                  targetUserId: me,
                  action: 'leave',
                );
                widget.onConversationDeleted?.call();
              },
            ),
            if (conv.myRole == 'owner') ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: const BorderSide(color: Colors.redAccent),
                ),
                icon: const Icon(Icons.delete_forever_outlined),
                label: const Text('Delete Group'),
                onPressed: () async {
                  await repo.deleteGroup(conv.id);
                  widget.onConversationDeleted?.call();
                },
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _quickAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 11.5)),
          ],
        ),
      ),
    );
  }

  Future<void> _showAddMemberDialog(
    BuildContext context,
    Conversation conv,
  ) async {
    final users = ref.read(allUsersProvider).valueOrNull ?? [];
    final existing = await ref
        .read(chatRepositoryProvider)
        .getGroupMembers(conv.id);
    final existingIds = existing.map((e) => e.userId).toSet();
    final candidates = users.where((u) => !existingIds.contains(u.id)).toList();
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Member to Group'),
        content: SizedBox(
          width: 340,
          child: candidates.isEmpty
              ? const Text('All registered users are already members.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (_, idx) {
                    final u = candidates[idx];
                    return ListTile(
                      title: Text(u.displayName),
                      subtitle: Text(u.publicId),
                      trailing: const Icon(Icons.add_circle_outline),
                      onTap: () async {
                        await ref
                            .read(chatRepositoryProvider)
                            .manageGroupMember(
                              conversationId: conv.id,
                              targetUserId: u.id,
                              action: 'add',
                            );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) setState(() {});
                      },
                    );
                  },
                ),
        ),
      ),
    );
  }

  Future<void> _showEditGroupDialog(
    BuildContext context,
    Conversation conv,
  ) async {
    final titleCtrl = TextEditingController(text: conv.title);
    final descCtrl = TextEditingController(text: conv.description ?? '');
    bool announceOnly = conv.isAnnouncementOnly;
    XFile? pickedAvatar;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Edit Group Info'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Group Name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(labelText: 'Description'),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Admins-only messaging'),
                value: announceOnly,
                onChanged: (v) => setDlg(() => announceOnly = v),
              ),
              TextButton.icon(
                icon: const Icon(Icons.image_outlined),
                label: Text(
                  pickedAvatar == null
                      ? 'Change Group Photo'
                      : 'Photo selected: ${pickedAvatar!.name}',
                ),
                onPressed: () async {
                  final img = await ImagePicker().pickImage(
                    source: ImageSource.gallery,
                  );
                  if (img != null) setDlg(() => pickedAvatar = img);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                await ref
                    .read(chatRepositoryProvider)
                    .updateGroupInfo(
                      conv.id,
                      title: titleCtrl.text,
                      description: descCtrl.text,
                      isAnnouncementOnly: announceOnly,
                      avatarFile: pickedAvatar,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                widget.onUpdated?.call();
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
