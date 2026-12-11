import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:intl/intl.dart';

import '../../../core/models/user_profile.dart';
import '../../../core/theme/app_colors.dart';
import '../../profile/data/profile_repository.dart';
import '../data/calls_repository.dart';
import '../data/webrtc_service.dart';
import '../models/call_session.dart';

/// Group Calls screen featuring SFU room token discovery via `livekit-token`
/// Edge Function with automatic multi-peer WebRTC mesh signaling fallback.
class GroupCallsScreen extends ConsumerStatefulWidget {
  final String? initialCallId;

  const GroupCallsScreen({super.key, this.initialCallId});

  @override
  ConsumerState<GroupCallsScreen> createState() => _GroupCallsScreenState();
}

class _GroupCallsScreenState extends ConsumerState<GroupCallsScreen> {
  final _roomTitleController = TextEditingController(text: 'Community Call');
  final Set<String> _selectedInvitees = {};

  WebRtcCallEngine? _engine;
  CallSession? _activeSession;
  String _transportMode = 'sfu_ready';
  StreamSubscription<CallSession?>? _sessionSub;
  StreamSubscription<Map<String, RTCVideoRenderer>>? _remoteSub;
  bool _isCreating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.initialCallId != null && widget.initialCallId!.isNotEmpty) {
        unawaited(_joinGroupCall(widget.initialCallId!));
      }
    });
  }

  @override
  void dispose() {
    _roomTitleController.dispose();
    _sessionSub?.cancel();
    _remoteSub?.cancel();
    unawaited(_engine?.dispose());
    super.dispose();
  }

  Future<void> _createAndStartGroupCall() async {
    if (_selectedInvitees.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select at least one participant to invite.'),
        ),
      );
      return;
    }

    setState(() => _isCreating = true);
    try {
      final repo = ref.read(callsRepositoryProvider);
      final callId = await repo.startCall(
        callType: 'group',
        participantIds: _selectedInvitees.toList(),
        title: _roomTitleController.text.trim().isEmpty
            ? 'Group Call'
            : _roomTitleController.text.trim(),
      );
      if (callId != null && mounted) {
        await _joinGroupCall(callId);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to create group call: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  Future<void> _joinGroupCall(String callId) async {
    await _engine?.dispose();
    await _sessionSub?.cancel();
    await _remoteSub?.cancel();

    final repo = ref.read(callsRepositoryProvider);
    final session = await repo.getCallSession(callId);
    if (session == null || !mounted) return;

    final sfuInfo = await repo.requestSfuToken(
      callId: session.id,
      roomName: session.sfuRoomId ?? session.id,
    );

    final engine = WebRtcCallEngine(
      callsRepo: repo,
      callId: session.id,
      withVideo: true,
    );

    setState(() {
      _engine = engine;
      _activeSession = session;
      _transportMode = sfuInfo['mode'] as String? ?? 'webrtc_mesh';
    });

    _remoteSub = engine.remoteRenderersStream.listen((_) {
      if (mounted) setState(() {});
    });

    await engine.initialize(isCaller: false);

    final me = repo.currentUserId;
    for (final p in session.participants) {
      if (p.userId != me && p.status == 'joined') {
        // Tie-break offer direction deterministically by lexicographic UID
        final shouldOffer = (me ?? '').compareTo(p.userId) < 0;
        await engine.connectToGroupPeer(p.userId, createOffer: shouldOffer);
      }
    }

    _sessionSub = repo.watchCallSession(session.id).listen((updated) async {
      if (!mounted || updated == null) return;
      setState(() => _activeSession = updated);
      if (updated.status == 'ended') {
        await _leaveLocally();
        return;
      }
      for (final p in updated.participants) {
        if (p.userId != me && p.status == 'joined') {
          final shouldOffer = (me ?? '').compareTo(p.userId) < 0;
          await engine.connectToGroupPeer(p.userId, createOffer: shouldOffer);
        }
      }
    });
  }

  Future<void> _leaveGroupCall({bool endForEveryone = false}) async {
    final session = _activeSession;
    await _leaveLocally();
    if (session != null) {
      await ref
          .read(callsRepositoryProvider)
          .endCall(session.id, endForAll: endForEveryone);
      ref.invalidate(callHistoryProvider('group'));
    }
  }

  Future<void> _leaveLocally() async {
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _remoteSub?.cancel();
    _remoteSub = null;
    await _engine?.dispose();
    if (mounted) {
      setState(() {
        _engine = null;
        _activeSession = null;
      });
    }
  }

  Future<void> _inviteMoreDialog(List<UserProfile> allUsers) async {
    final session = _activeSession;
    if (session == null) return;
    final existingIds = session.participants.map((p) => p.userId).toSet();
    final candidates = allUsers
        .where((u) => !existingIds.contains(u.id))
        .toList();

    final picked = <String>{};
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Invite Participants'),
          content: SizedBox(
            width: 360,
            child: candidates.isEmpty
                ? const Text('All registered users are already in this call.')
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    itemBuilder: (_, idx) {
                      final u = candidates[idx];
                      return CheckboxListTile(
                        title: Text(u.displayName),
                        subtitle: Text(u.publicId),
                        value: picked.contains(u.id),
                        onChanged: (v) => setDlg(() {
                          if (v == true) {
                            picked.add(u.id);
                          } else {
                            picked.remove(u.id);
                          }
                        }),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                if (picked.isNotEmpty) {
                  await ref
                      .read(callsRepositoryProvider)
                      .inviteGroupParticipants(session.id, picked.toList());
                }
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Invite'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final users = ref.watch(allUsersProvider).valueOrNull ?? [];
    final historyAsync = ref.watch(callHistoryProvider('group'));
    final theme = Theme.of(context);

    if (_activeSession != null && _engine != null) {
      return _buildActiveGroupRoom(theme, users);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Group Calls'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              ref.invalidate(allUsersProvider);
              ref.invalidate(callHistoryProvider('group'));
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Create Group Call Room',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _roomTitleController,
                          decoration: const InputDecoration(
                            labelText: 'Room / Meeting Title',
                            prefixIcon: Icon(Icons.groups_outlined),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Invite Participants (${_selectedInvitees.length} selected)',
                          style: theme.textTheme.labelLarge,
                        ),
                        const SizedBox(height: 8),
                        if (users.isEmpty)
                          const Text('No other registered users found.')
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: users.map((u) {
                              final selected = _selectedInvitees.contains(u.id);
                              return FilterChip(
                                avatar: CircleAvatar(
                                  child: Text(
                                    u.displayName.isNotEmpty
                                        ? u.displayName[0].toUpperCase()
                                        : 'U',
                                  ),
                                ),
                                label: Text(u.displayName),
                                selected: selected,
                                onSelected: (val) => setState(() {
                                  if (val) {
                                    _selectedInvitees.add(u.id);
                                  } else {
                                    _selectedInvitees.remove(u.id);
                                  }
                                }),
                              );
                            }).toList(),
                          ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          icon: _isCreating
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.video_call_rounded),
                          label: const Text('Launch Group Call'),
                          onPressed: _isCreating
                              ? null
                              : _createAndStartGroupCall,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'Group Call Rooms & History',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                historyAsync.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (e, _) => Text('Error: $e'),
                  data: (calls) {
                    if (calls.isEmpty) {
                      return const Card(
                        child: Padding(
                          padding: EdgeInsets.all(18),
                          child: Text('No group calls started yet.'),
                        ),
                      );
                    }
                    return Column(
                      children: calls.map((c) {
                        final isActive =
                            c.status == 'ringing' || c.status == 'active';
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: isActive
                                  ? AppColors.success.withValues(alpha: 0.15)
                                  : theme.colorScheme.primaryContainer,
                              child: Icon(
                                Icons.groups_rounded,
                                color: isActive
                                    ? AppColors.success
                                    : theme.colorScheme.primary,
                              ),
                            ),
                            title: Text(
                              c.title ?? 'Group Call',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: Text(
                              '${c.participants.length} participants • ${c.status.toUpperCase()} • ${DateFormat.MMMd().add_jm().format(c.startedAt.toLocal())}',
                            ),
                            trailing: isActive
                                ? FilledButton(
                                    onPressed: () => _joinGroupCall(c.id),
                                    child: const Text('Join'),
                                  )
                                : null,
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveGroupRoom(ThemeData theme, List<UserProfile> allUsers) {
    final session = _activeSession!;
    final engine = _engine!;
    final me = ref.read(callsRepositoryProvider).currentUserId;
    final isHost = session.initiatorId == me;
    final activeParticipants = session.participants
        .where((p) => p.status != 'left')
        .toList();

    return Scaffold(
      backgroundColor: AppColors.darkBackground,
      appBar: AppBar(
        backgroundColor: AppColors.primaryDark,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(session.title ?? 'Group Call'),
            Text(
              '${activeParticipants.length} participants • ${_transportMode == 'sfu' ? 'SFU LiveKit' : 'WebRTC Room'}',
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: AppColors.accentAmber),
            icon: const Icon(Icons.person_add_outlined, size: 18),
            label: const Text('Invite'),
            onPressed: () => _inviteMoreDialog(allUsers),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 340,
                childAspectRatio: 4 / 3,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: activeParticipants.length,
              itemBuilder: (context, index) {
                final p = activeParticipants[index];
                final isMe = p.userId == me;
                final renderer = isMe
                    ? (engine.isCameraOn ? engine.localRenderer : null)
                    : engine.remoteRenderers[p.userId];
                final isSpeaking = p.status == 'joined' && !p.isMuted;

                return Container(
                  decoration: BoxDecoration(
                    color: AppColors.darkSurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isSpeaking
                          ? AppColors.success
                          : AppColors.darkBorder,
                      width: isSpeaking ? 2 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    children: [
                      if (renderer != null && (isMe || p.isCameraOn))
                        Positioned.fill(
                          child: RTCVideoView(
                            renderer,
                            mirror: isMe,
                            objectFit: RTCVideoViewObjectFit
                                .RTCVideoViewObjectFitCover,
                          ),
                        )
                      else
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircleAvatar(
                                radius: 28,
                                backgroundColor: AppColors.primary,
                                child: Text(
                                  p.displayName.isNotEmpty
                                      ? p.displayName[0].toUpperCase()
                                      : 'P',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                p.status.toUpperCase(),
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Positioned(
                        left: 10,
                        bottom: 10,
                        right: 10,
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    p.isMuted
                                        ? Icons.mic_off_rounded
                                        : Icons.mic_rounded,
                                    color: p.isMuted
                                        ? Colors.redAccent
                                        : AppColors.success,
                                    size: 14,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    isMe
                                        ? '${p.displayName} (You)'
                                        : p.displayName,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            if (isHost && !isMe)
                              IconButton(
                                icon: const Icon(
                                  Icons.person_remove_outlined,
                                  color: Colors.redAccent,
                                  size: 18,
                                ),
                                tooltip: 'Remove participant',
                                onPressed: () => ref
                                    .read(callsRepositoryProvider)
                                    .removeGroupParticipant(
                                      session.id,
                                      p.userId,
                                    ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
            color: AppColors.primaryDark,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton.filledTonal(
                  icon: Icon(
                    engine.isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  ),
                  onPressed: () {
                    engine.toggleMute();
                    setState(() {});
                  },
                ),
                const SizedBox(width: 16),
                IconButton.filledTonal(
                  icon: Icon(
                    engine.isCameraOn
                        ? Icons.videocam_rounded
                        : Icons.videocam_off_rounded,
                  ),
                  onPressed: () async {
                    await engine.toggleCamera();
                    setState(() {});
                  },
                ),
                const SizedBox(width: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.call_end_rounded),
                  label: const Text('Leave Call'),
                  onPressed: () => _leaveGroupCall(endForEveryone: false),
                ),
                if (isHost) ...[
                  const SizedBox(width: 12),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: const BorderSide(color: Colors.redAccent),
                    ),
                    onPressed: () => _leaveGroupCall(endForEveryone: true),
                    child: const Text('End For All'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
