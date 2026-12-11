import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/errors/error_handler.dart';
import '../../../core/router/route_names.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../../calls/data/calls_repository.dart';
import '../data/chat_repository.dart';
import '../data/chat_storage_service.dart';
import '../data/presence_service.dart';
import '../models/chat_message.dart';
import '../models/conversation.dart';
import 'widgets/chat_info_panel.dart';
import 'widgets/message_bubble.dart';
import 'widgets/voice_recorder_widget.dart';

final chatMessagesStreamProvider =
    StreamProvider.family<List<ChatMessage>, String>((ref, convId) {
      return ref.watch(chatRepositoryProvider).streamMessages(convId);
    });

final conversationDetailsProvider =
    FutureProvider.family<Conversation?, String>((ref, convId) {
      return ref.watch(chatRepositoryProvider).getConversation(convId);
    });

class ChatConversationScreen extends ConsumerStatefulWidget {
  final String conversationId;
  final bool embedded;
  final VoidCallback? onToggleInfoPanel;
  final VoidCallback? onConversationClosed;

  const ChatConversationScreen({
    super.key,
    required this.conversationId,
    this.embedded = false,
    this.onToggleInfoPanel,
    this.onConversationClosed,
  });

  @override
  ConsumerState<ChatConversationScreen> createState() =>
      _ChatConversationScreenState();
}

class _ChatConversationScreenState
    extends ConsumerState<ChatConversationScreen> {
  final _textController = TextEditingController();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();

  bool _isSending = false;
  bool _showSearch = false;
  bool _showEmojiPicker = false;
  double? _uploadProgress;
  String _searchFilter = '';
  ChatMessage? _replyingTo;
  ChatMessage? _editingMessage;
  Timer? _typingIdleTimer;
  bool _isCurrentlyTyping = false;

  static const List<String> _emojis = [
    '😀',
    '😂',
    '😍',
    '🙏',
    '👍',
    '❤️',
    '🔥',
    '🎉',
    '👏',
    '🤝',
    '😮',
    '😢',
    '✅',
    '🚀',
    '💯',
    '🌟',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        ref
            .read(chatRepositoryProvider)
            .markConversationRead(widget.conversationId),
      );
    });
  }

  @override
  void didUpdateWidget(covariant ChatConversationScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _replyingTo = null;
      _editingMessage = null;
      _searchFilter = '';
      _showSearch = false;
      _textController.clear();
      unawaited(
        ref
            .read(chatRepositoryProvider)
            .markConversationRead(widget.conversationId),
      );
    }
  }

  @override
  void dispose() {
    _typingIdleTimer?.cancel();
    if (_isCurrentlyTyping) {
      unawaited(
        ref
            .read(presenceServiceProvider)
            .setTypingStatus(widget.conversationId, false),
      );
    }
    _textController.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onTextChanged(String value) {
    final hasText = value.trim().isNotEmpty;
    final presence = ref.read(presenceServiceProvider);

    if (hasText && !_isCurrentlyTyping) {
      _isCurrentlyTyping = true;
      unawaited(presence.setTypingStatus(widget.conversationId, true));
    }

    _typingIdleTimer?.cancel();
    if (hasText) {
      _typingIdleTimer = Timer(const Duration(seconds: 3), () {
        if (_isCurrentlyTyping) {
          _isCurrentlyTyping = false;
          unawaited(presence.setTypingStatus(widget.conversationId, false));
        }
      });
    } else if (_isCurrentlyTyping) {
      _isCurrentlyTyping = false;
      unawaited(presence.setTypingStatus(widget.conversationId, false));
    }
  }

  Future<void> _handleSendText() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;

    setState(() => _isSending = true);
    _textController.clear();
    _typingIdleTimer?.cancel();
    _isCurrentlyTyping = false;

    try {
      final repo = ref.read(chatRepositoryProvider);
      if (_editingMessage != null) {
        await repo.editMessage(_editingMessage!.id, text);
        setState(() => _editingMessage = null);
      } else {
        await repo.sendMessage(
          conversationId: widget.conversationId,
          body: text,
          replyToId: _replyingTo?.id,
        );
        setState(() => _replyingTo = null);
      }
      ref.invalidate(chatMessagesStreamProvider(widget.conversationId));
      ref.invalidate(conversationsListProvider);
      _scrollToBottom();
    } catch (e) {
      if (mounted) ErrorHandler.showSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _pickAndSendImage(ImageSource source) async {
    try {
      final picked = await ImagePicker().pickImage(source: source);
      if (picked == null) return;
      setState(() => _uploadProgress = 0.05);
      final uploaded = await ref
          .read(chatStorageServiceProvider)
          .uploadXFile(
            conversationId: widget.conversationId,
            file: picked,
            onProgress: (p) {
              if (mounted) setState(() => _uploadProgress = p);
            },
          );
      await ref
          .read(chatRepositoryProvider)
          .sendMessage(
            conversationId: widget.conversationId,
            body: '',
            type: 'image',
            mediaUrl: uploaded.storagePath,
            mediaMime: uploaded.mimeType,
            mediaBytes: uploaded.sizeBytes,
            attachmentName: uploaded.fileName,
            replyToId: _replyingTo?.id,
          );
      setState(() => _replyingTo = null);
      ref.invalidate(chatMessagesStreamProvider(widget.conversationId));
      _scrollToBottom();
    } catch (e) {
      if (mounted) ErrorHandler.showSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _uploadProgress = null);
    }
  }

  Future<void> _pickAndSendFile() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'pdf',
          'doc',
          'docx',
          'xls',
          'xlsx',
          'ppt',
          'pptx',
          'txt',
          'csv',
          'zip',
          'mp4',
          'mov',
          'mp3',
          'm4a',
          'wav',
          'jpg',
          'jpeg',
          'png',
          'webp',
        ],
      );
      if (files.isEmpty) return;
      final file = files.first;

      setState(() => _uploadProgress = 0.05);
      final storage = ref.read(chatStorageServiceProvider);
      final uploaded = await storage.uploadXFile(
        conversationId: widget.conversationId,
        file: file.xFile,
        onProgress: (p) {
          if (mounted) setState(() => _uploadProgress = p);
        },
      );
      final msgType = storage.classifyMessageType(uploaded.mimeType);
      await ref
          .read(chatRepositoryProvider)
          .sendMessage(
            conversationId: widget.conversationId,
            body: msgType == 'file' ? uploaded.fileName : '',
            type: msgType,
            mediaUrl: uploaded.storagePath,
            mediaMime: uploaded.mimeType,
            mediaBytes: uploaded.sizeBytes,
            attachmentName: uploaded.fileName,
            replyToId: _replyingTo?.id,
          );
      setState(() => _replyingTo = null);
      ref.invalidate(chatMessagesStreamProvider(widget.conversationId));
      _scrollToBottom();
    } catch (e) {
      if (mounted) ErrorHandler.showSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _uploadProgress = null);
    }
  }

  Future<void> _sendVoiceNote(String path, int durationSeconds) async {
    try {
      setState(() => _uploadProgress = 0.1);
      final uploaded = await ref
          .read(chatStorageServiceProvider)
          .uploadRecordedVoice(
            conversationId: widget.conversationId,
            recordedPathOrBlob: path,
            onProgress: (p) {
              if (mounted) setState(() => _uploadProgress = p);
            },
          );
      await ref
          .read(chatRepositoryProvider)
          .sendMessage(
            conversationId: widget.conversationId,
            body: 'Voice message',
            type: 'audio',
            mediaUrl: uploaded.storagePath,
            mediaMime: uploaded.mimeType,
            mediaBytes: uploaded.sizeBytes,
            durationSeconds: durationSeconds,
            attachmentName: uploaded.fileName,
            replyToId: _replyingTo?.id,
          );
      setState(() => _replyingTo = null);
      ref.invalidate(chatMessagesStreamProvider(widget.conversationId));
      _scrollToBottom();
    } catch (e) {
      if (mounted) ErrorHandler.showSnackBar(context, e);
    } finally {
      if (mounted) setState(() => _uploadProgress = null);
    }
  }

  Future<void> _showForwardDialog(ChatMessage msg) async {
    final convs = ref.read(conversationsListProvider).valueOrNull ?? [];
    final targets = convs.where((c) => c.id != widget.conversationId).toList();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Forward Message'),
        content: SizedBox(
          width: 340,
          child: targets.isEmpty
              ? const Text('No other conversations available.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: targets.length,
                  itemBuilder: (_, idx) {
                    final c = targets[idx];
                    return ListTile(
                      leading: Icon(
                        c.isGroup ? Icons.groups_rounded : Icons.person_rounded,
                      ),
                      title: Text(c.title),
                      onTap: () async {
                        await ref
                            .read(chatRepositoryProvider)
                            .forwardMessage(msg, c.id);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Forwarded to ${c.title}')),
                          );
                        }
                      },
                    );
                  },
                ),
        ),
      ),
    );
  }

  Future<void> _showReportDialog(ChatMessage msg) async {
    String selectedReason = 'Spam or unwanted';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Report Message'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children:
                [
                      'Spam or unwanted',
                      'Harassment or abuse',
                      'Inappropriate media',
                    ]
                    .map(
                      (r) => RadioListTile<String>(
                        title: Text(r),
                        value: r,
                        groupValue: selectedReason,
                        onChanged: (v) {
                          if (v != null) setDlg(() => selectedReason = v);
                        },
                      ),
                    )
                    .toList(),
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
                    .reportMessage(
                      conversationId: widget.conversationId,
                      messageId: msg.id,
                      reportedUserId: msg.senderId,
                      reason: selectedReason,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Report submitted for review.'),
                    ),
                  );
                }
              },
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent + 100,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(
      chatMessagesStreamProvider(widget.conversationId),
    );
    final convAsync = ref.watch(
      conversationDetailsProvider(widget.conversationId),
    );
    final conv = convAsync.valueOrNull;
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final typingUsers =
        ref.watch(typingUsersProvider(widget.conversationId)).valueOrNull ?? [];
    final currentUserId = ref.watch(chatRepositoryProvider).currentUserId ?? '';
    final theme = Theme.of(context);

    final isOnline =
        conv?.otherUserId != null &&
        (presenceMap[conv!.otherUserId]?.isOnline ?? false);

    String statusSubtitle = '';
    if (typingUsers.isNotEmpty) {
      if (typingUsers.length == 1) {
        statusSubtitle = '${typingUsers.first.displayName} is typing...';
      } else {
        statusSubtitle = '${typingUsers.length} people are typing...';
      }
    } else if (conv != null) {
      if (conv.isGroup) {
        statusSubtitle = conv.isAnnouncementOnly
            ? 'Announcement channel'
            : 'Group conversation';
      } else if (isOnline) {
        statusSubtitle = 'Online';
      } else if (conv.otherUserShowLastSeen && conv.otherUserLastSeen != null) {
        statusSubtitle =
            'Last seen ${DateFormat.MMMd().add_jm().format(conv.otherUserLastSeen!.toLocal())}';
      } else {
        statusSubtitle = 'Offline';
      }
    }

    // Mark read whenever new messages arrive while screen is visible
    ref.listen(chatMessagesStreamProvider(widget.conversationId), (_, next) {
      if (next.hasValue && (next.value?.isNotEmpty ?? false)) {
        unawaited(
          ref
              .read(chatRepositoryProvider)
              .markConversationRead(widget.conversationId),
        );
      }
    });

    final appBar = AppBar(
      automaticallyImplyLeading: !widget.embedded,
      title: _showSearch
          ? TextField(
              controller: _searchController,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search messages in chat...',
                border: InputBorder.none,
              ),
              onChanged: (v) => setState(() => _searchFilter = v.trim()),
            )
          : Row(
              children: [
                Stack(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: Icon(
                        conv?.isGroup == true
                            ? Icons.groups_rounded
                            : Icons.person_rounded,
                        color: theme.colorScheme.primary,
                        size: 20,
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
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        conv?.title ?? 'Chat',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (statusSubtitle.isNotEmpty)
                        Text(
                          statusSubtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: typingUsers.isNotEmpty || isOnline
                                ? AppColors.success
                                : theme.colorScheme.onSurfaceVariant,
                            fontWeight: typingUsers.isNotEmpty
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
      actions: [
        IconButton(
          icon: Icon(_showSearch ? Icons.close_rounded : Icons.search_rounded),
          tooltip: 'Search chat history',
          onPressed: () {
            setState(() {
              _showSearch = !_showSearch;
              if (!_showSearch) {
                _searchController.clear();
                _searchFilter = '';
              }
            });
          },
        ),
        if (conv != null && !conv.isGroup && conv.otherUserId != null) ...[
          IconButton(
            icon: const Icon(Icons.call_outlined),
            tooltip: 'Voice Call',
            onPressed: () async {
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
          IconButton(
            icon: const Icon(Icons.videocam_outlined),
            tooltip: 'Video Call',
            onPressed: () async {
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
        if (conv != null)
          IconButton(
            icon: const Icon(Icons.info_outline_rounded),
            tooltip: 'Conversation Info',
            onPressed:
                widget.onToggleInfoPanel ??
                () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => SizedBox(
                    height: MediaQuery.of(context).size.height * 0.8,
                    child: ChatInfoPanel(
                      conversation: conv,
                      onUpdated: () => ref.invalidate(
                        conversationDetailsProvider(widget.conversationId),
                      ),
                      onConversationDeleted: () {
                        Navigator.of(context).pop();
                        ref.invalidate(conversationsListProvider);
                        context.go(RouteNames.chat);
                      },
                    ),
                  ),
                ),
          ),
      ],
    );

    return Scaffold(
      appBar: appBar,
      body: Column(
        children: [
          if (_uploadProgress != null)
            LinearProgressIndicator(value: _uploadProgress),
          Expanded(
            child: messagesAsync.when(
              loading: () =>
                  const LoadingIndicator(message: 'Loading conversation...'),
              error: (err, _) => Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.error_outline_rounded, size: 42),
                    const SizedBox(height: 8),
                    Text('Unable to load messages: $err'),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: () => ref.invalidate(
                        chatMessagesStreamProvider(widget.conversationId),
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
              data: (allMessages) {
                final pinnedMsg = allMessages
                    .where((m) => m.isPinned)
                    .lastOrNull;
                final messages = _searchFilter.isEmpty
                    ? allMessages
                    : allMessages
                          .where(
                            (m) => m.body.toLowerCase().contains(
                              _searchFilter.toLowerCase(),
                            ),
                          )
                          .toList();

                return Column(
                  children: [
                    if (pinnedMsg != null)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        color: theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.45,
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.push_pin_rounded, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Pinned: ${pinnedMsg.body.isNotEmpty ? pinnedMsg.body : (pinnedMsg.attachmentName ?? 'Media')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.close_rounded, size: 16),
                              onPressed: () => ref
                                  .read(chatRepositoryProvider)
                                  .pinMessage(pinnedMsg.id, false),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: messages.isEmpty
                          ? Center(
                              child: Text(
                                _searchFilter.isNotEmpty
                                    ? 'No messages matching "$_searchFilter".'
                                    : 'Say hello! Send a message, voice note, or file.',
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollController,
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              itemCount: messages.length,
                              itemBuilder: (context, index) {
                                final msg = messages[index];
                                final isMe = msg.senderId == currentUserId;
                                final repo = ref.read(chatRepositoryProvider);
                                return MessageBubble(
                                  message: msg,
                                  isMe: isMe,
                                  isGroup: conv?.isGroup ?? false,
                                  onReply: () => setState(() {
                                    _editingMessage = null;
                                    _replyingTo = msg;
                                  }),
                                  onEdit: isMe && msg.type == 'text'
                                      ? () => setState(() {
                                          _replyingTo = null;
                                          _editingMessage = msg;
                                          _textController.text = msg.body;
                                        })
                                      : null,
                                  onDeleteForMe: () async {
                                    await repo.deleteMessageForMe(msg.id);
                                    ref.invalidate(
                                      chatMessagesStreamProvider(
                                        widget.conversationId,
                                      ),
                                    );
                                  },
                                  onDeleteForEveryone: isMe
                                      ? () async {
                                          try {
                                            await repo.deleteMessageForEveryone(
                                              msg.id,
                                            );
                                            ref.invalidate(
                                              chatMessagesStreamProvider(
                                                widget.conversationId,
                                              ),
                                            );
                                          } catch (e) {
                                            if (context.mounted) {
                                              ErrorHandler.showSnackBar(
                                                context,
                                                e,
                                              );
                                            }
                                          }
                                        }
                                      : null,
                                  onForward: () => _showForwardDialog(msg),
                                  onPinToggle: () =>
                                      repo.pinMessage(msg.id, !msg.isPinned),
                                  onReact: (emoji) =>
                                      repo.toggleReaction(msg.id, emoji),
                                  onReport: () => _showReportDialog(msg),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),

          // Reply / Edit Preview Bar
          if (_replyingTo != null || _editingMessage != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: theme.colorScheme.surfaceContainerHighest,
              child: Row(
                children: [
                  Icon(
                    _editingMessage != null
                        ? Icons.edit_rounded
                        : Icons.reply_rounded,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _editingMessage != null
                              ? 'Editing message'
                              : 'Replying to ${_replyingTo!.senderName ?? 'message'}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        Text(
                          (_editingMessage ?? _replyingTo)!.body,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () {
                      setState(() {
                        _replyingTo = null;
                        _editingMessage = null;
                      });
                    },
                  ),
                ],
              ),
            ),

          // Emoji Picker Tray
          if (_showEmojiPicker)
            Container(
              height: 52,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.5,
              ),
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: _emojis
                    .map(
                      (e) => InkWell(
                        onTap: () {
                          _textController.text = '${_textController.text}$e';
                          _onTextChanged(_textController.text);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 22)),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),

          const Divider(height: 1),
          // Composer Bar
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(
                      _showEmojiPicker
                          ? Icons.keyboard_rounded
                          : Icons.emoji_emotions_outlined,
                    ),
                    tooltip: 'Emoji',
                    onPressed: () =>
                        setState(() => _showEmojiPicker = !_showEmojiPicker),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.attach_file_rounded),
                    tooltip: 'Attach image, video, or document',
                    onSelected: (choice) {
                      if (choice == 'photo') {
                        unawaited(_pickAndSendImage(ImageSource.gallery));
                      } else if (choice == 'camera') {
                        unawaited(_pickAndSendImage(ImageSource.camera));
                      } else if (choice == 'file') {
                        unawaited(_pickAndSendFile());
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'photo',
                        child: ListTile(
                          dense: true,
                          leading: Icon(Icons.photo_outlined),
                          title: Text('Photo / Image'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'camera',
                        child: ListTile(
                          dense: true,
                          leading: Icon(Icons.camera_alt_outlined),
                          title: Text('Camera'),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'file',
                        child: ListTile(
                          dense: true,
                          leading: Icon(Icons.insert_drive_file_outlined),
                          title: Text('Document / Video / PDF / Word / Excel'),
                        ),
                      ),
                    ],
                  ),
                  VoiceRecorderWidget(onRecordingComplete: _sendVoiceNote),
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      minLines: 1,
                      maxLines: 4,
                      onChanged: _onTextChanged,
                      decoration: const InputDecoration(
                        hintText: 'Write a message...',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                      onSubmitted: (_) => _handleSendText(),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    icon: _isSending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                    onPressed: _isSending ? null : _handleSendText,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
