import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../blog/presentation/widgets/audio_player_widget.dart';
import '../../data/chat_storage_service.dart';
import '../../models/chat_message.dart';

class MessageBubble extends ConsumerWidget {
  final ChatMessage message;
  final bool isMe;
  final bool isGroup;
  final VoidCallback? onReply;
  final VoidCallback? onEdit;
  final VoidCallback? onDeleteForMe;
  final VoidCallback? onDeleteForEveryone;
  final VoidCallback? onForward;
  final VoidCallback? onPinToggle;
  final ValueChanged<String>? onReact;
  final VoidCallback? onReport;

  const MessageBubble({
    super.key,
    required this.message,
    required this.isMe,
    this.isGroup = false,
    this.onReply,
    this.onEdit,
    this.onDeleteForMe,
    this.onDeleteForEveryone,
    this.onForward,
    this.onPinToggle,
    this.onReact,
    this.onReport,
  });

  static const List<String> quickEmojis = ['👍', '❤️', '😂', '😮', '🙏', '🔥'];

  String _formatSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (message.type == 'system') {
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 20),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.7,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            message.body,
            style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final timeStr = DateFormat.jm().format(message.createdAt.toLocal());
    final bg = isMe
        ? (isDark ? AppColors.primary : const Color(0xFF0B3B32))
        : (isDark ? AppColors.darkSurface : Colors.white);
    final fg = isMe
        ? Colors.white
        : (isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary);

    // Group reactions by emoji
    final reactionCounts = <String, int>{};
    for (final r in message.reactions) {
      reactionCounts[r.emoji] = (reactionCounts[r.emoji] ?? 0) + 1;
    }

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () => _showContextMenu(context),
        onSecondaryTap: () => _showContextMenu(context),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.72 > 460
                ? 460
                : MediaQuery.of(context).size.width * 0.76,
          ),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isMe ? 16 : 4),
                bottomRight: Radius.circular(isMe ? 4 : 16),
              ),
              border: !isMe
                  ? Border.all(
                      color: isDark
                          ? AppColors.darkBorder
                          : AppColors.lightBorder,
                    )
                  : null,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: isMe
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                // Header row (sender name in group + options button)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isMe && isGroup && message.senderName != null) ...[
                      Text(
                        message.senderName!,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                          color: isDark
                              ? AppColors.accentAmber
                              : AppColors.primaryLight,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (message.isForwarded) ...[
                      Icon(
                        Icons.forward_rounded,
                        size: 13,
                        color: fg.withValues(alpha: 0.7),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        'Forwarded',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontStyle: FontStyle.italic,
                          color: fg.withValues(alpha: 0.7),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (message.isPinned)
                      const Icon(
                        Icons.push_pin_rounded,
                        size: 13,
                        color: AppColors.accentAmber,
                      ),
                  ],
                ),

                // Reply preview block
                if (message.replyToId != null && !message.deletedForEveryone)
                  Container(
                    margin: const EdgeInsets.only(top: 4, bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: isMe
                          ? Colors.white.withValues(alpha: 0.12)
                          : theme.colorScheme.primaryContainer.withValues(
                              alpha: 0.5,
                            ),
                      borderRadius: BorderRadius.circular(8),
                      border: Border(
                        left: BorderSide(
                          color: isMe
                              ? AppColors.accentAmber
                              : theme.colorScheme.primary,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (message.replySenderName != null)
                          Text(
                            message.replySenderName!,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: isMe
                                  ? AppColors.accentAmber
                                  : theme.colorScheme.primary,
                            ),
                          ),
                        Text(
                          message.replyPreviewText ?? 'Replied message',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: fg.withValues(alpha: 0.8),
                          ),
                        ),
                      ],
                    ),
                  ),

                // Content body
                if (message.deletedForEveryone)
                  Text(
                    '🚫 This message was deleted',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontStyle: FontStyle.italic,
                      color: fg.withValues(alpha: 0.65),
                    ),
                  )
                else ...[
                  if (message.mediaPath != null &&
                      message.mediaPath!.isNotEmpty)
                    _buildMediaWidget(context, ref, fg, theme),
                  if (message.body.isNotEmpty &&
                      message.type != 'audio' &&
                      !(message.type == 'file' &&
                          message.body == message.attachmentName))
                    Text(
                      message.body,
                      style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                    ),
                ],

                // Reactions pills
                if (reactionCounts.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: reactionCounts.entries.map((entry) {
                      return InkWell(
                        onTap: () => onReact?.call(entry.key),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: isMe
                                ? Colors.white.withValues(alpha: 0.16)
                                : theme.colorScheme.primaryContainer.withValues(
                                    alpha: 0.6,
                                  ),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '${entry.key} ${entry.value}',
                            style: TextStyle(fontSize: 11.5, color: fg),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],

                // Footer row (edited, timestamp, receipts, quick menu)
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (message.isEdited && !message.deletedForEveryone) ...[
                      Text(
                        'edited • ',
                        style: TextStyle(
                          fontSize: 10,
                          fontStyle: FontStyle.italic,
                          color: fg.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                    Text(
                      timeStr,
                      style: TextStyle(
                        fontSize: 10,
                        color: fg.withValues(alpha: 0.72),
                      ),
                    ),
                    if (isMe) ...[
                      const SizedBox(width: 4),
                      Icon(
                        message.isRead
                            ? Icons.done_all_rounded
                            : message.isDelivered
                            ? Icons.done_all_rounded
                            : Icons.done_rounded,
                        size: 14,
                        color: message.isRead
                            ? AppColors.accentAmber
                            : fg.withValues(alpha: 0.7),
                      ),
                    ],
                    const SizedBox(width: 4),
                    InkWell(
                      onTap: () => _showContextMenu(context),
                      child: Icon(
                        Icons.more_horiz_rounded,
                        size: 15,
                        color: fg.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMediaWidget(
    BuildContext context,
    WidgetRef ref,
    Color fg,
    ThemeData theme,
  ) {
    final storage = ref.read(chatStorageServiceProvider);
    return FutureBuilder<String>(
      future: storage.getSignedUrl(message.mediaPath!),
      builder: (context, snapshot) {
        final resolvedUrl = snapshot.data ?? message.mediaPath!;

        if (message.type == 'image') {
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GestureDetector(
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => Dialog(
                  backgroundColor: Colors.black,
                  child: InteractiveViewer(
                    child: CachedNetworkImage(imageUrl: resolvedUrl),
                  ),
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: CachedNetworkImage(
                  imageUrl: resolvedUrl,
                  height: 200,
                  width: 260,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => const SizedBox(
                    height: 160,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  errorWidget: (_, _, _) => const SizedBox(
                    height: 100,
                    child: Center(child: Icon(Icons.broken_image_outlined)),
                  ),
                ),
              ),
            ),
          );
        }

        if (message.type == 'audio') {
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SizedBox(
              width: 260,
              child: AudioPlayerWidget(
                audioUrl: resolvedUrl,
                title: message.mediaDurationSeconds != null
                    ? 'Voice note (${message.mediaDurationSeconds}s)'
                    : 'Voice Message',
              ),
            ),
          );
        }

        // Video or Document / File attachment card
        final isVideo = message.type == 'video';
        final fileName =
            message.attachmentName ?? (isVideo ? 'Video clip' : 'Document');
        final sizeLabel = _formatSize(message.mediaSize);

        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: isMe
                ? Colors.white.withValues(alpha: 0.12)
                : theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isVideo
                    ? Icons.videocam_rounded
                    : Icons.insert_drive_file_rounded,
                color: isMe ? AppColors.accentAmber : theme.colorScheme.primary,
                size: 28,
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    if (sizeLabel.isNotEmpty)
                      Text(
                        sizeLabel,
                        style: TextStyle(
                          color: fg.withValues(alpha: 0.7),
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.download_rounded, color: fg),
                tooltip: 'Download / Open',
                onPressed: () => launchUrl(
                  Uri.parse(resolvedUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showContextMenu(BuildContext context) {
    if (message.deletedForEveryone) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Quick Emoji Reactions Row
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: quickEmojis
                    .map(
                      (e) => InkWell(
                        onTap: () {
                          Navigator.of(ctx).pop();
                          onReact?.call(e);
                        },
                        child: Text(e, style: const TextStyle(fontSize: 26)),
                      ),
                    )
                    .toList(),
              ),
            ),
            const Divider(height: 1),
            if (onReply != null)
              ListTile(
                leading: const Icon(Icons.reply_rounded),
                title: const Text('Reply'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onReply!();
                },
              ),
            if (message.body.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy text'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: message.body));
                  Navigator.of(ctx).pop();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Copied to clipboard')),
                  );
                },
              ),
            if (onForward != null)
              ListTile(
                leading: const Icon(Icons.forward_rounded),
                title: const Text('Forward'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onForward!();
                },
              ),
            if (onPinToggle != null)
              ListTile(
                leading: Icon(
                  message.isPinned
                      ? Icons.push_pin_outlined
                      : Icons.push_pin_rounded,
                ),
                title: Text(message.isPinned ? 'Unpin message' : 'Pin message'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onPinToggle!();
                },
              ),
            if (isMe && message.type == 'text' && onEdit != null)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit message'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onEdit!();
                },
              ),
            if (onDeleteForMe != null)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Delete for me'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onDeleteForMe!();
                },
              ),
            if (isMe && onDeleteForEveryone != null)
              ListTile(
                leading: const Icon(
                  Icons.delete_forever_outlined,
                  color: Colors.redAccent,
                ),
                title: const Text(
                  'Delete for everyone',
                  style: TextStyle(color: Colors.redAccent),
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onDeleteForEveryone!();
                },
              ),
            if (!isMe && onReport != null)
              ListTile(
                leading: const Icon(Icons.flag_outlined, color: Colors.orange),
                title: const Text('Report message'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onReport!();
                },
              ),
          ],
        ),
      ),
    );
  }
}
