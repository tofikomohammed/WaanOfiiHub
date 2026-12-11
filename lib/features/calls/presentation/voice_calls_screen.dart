import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/models/user_profile.dart';
import '../../../core/theme/app_colors.dart';
import '../../chat/data/presence_service.dart';
import '../../profile/data/profile_repository.dart';
import '../data/calls_repository.dart';
import '../data/webrtc_service.dart';
import '../models/call_session.dart';

class VoiceCallsScreen extends ConsumerStatefulWidget {
  final String? initialCallId;
  final String? initialPeerId;

  const VoiceCallsScreen({super.key, this.initialCallId, this.initialPeerId});

  @override
  ConsumerState<VoiceCallsScreen> createState() => _VoiceCallsScreenState();
}

class _VoiceCallsScreenState extends ConsumerState<VoiceCallsScreen> {
  WebRtcCallEngine? _engine;
  CallSession? _activeSession;
  String _connectionStatus = 'Idle';
  Duration _elapsed = Duration.zero;
  Timer? _durationTimer;
  StreamSubscription<CallSession?>? _sessionSub;
  StreamSubscription<String>? _connSub;
  bool _isStarting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.initialCallId != null && widget.initialCallId!.isNotEmpty) {
        unawaited(_attachToExistingCall(widget.initialCallId!));
      } else if (widget.initialPeerId != null &&
          widget.initialPeerId!.isNotEmpty) {
        unawaited(_startVoiceCall(widget.initialPeerId!));
      }
    });
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _sessionSub?.cancel();
    _connSub?.cancel();
    unawaited(_engine?.dispose());
    super.dispose();
  }

  Future<void> _attachToExistingCall(String callId) async {
    final repo = ref.read(callsRepositoryProvider);
    final session = await repo.getCallSession(callId);
    if (session == null || !mounted) return;
    final me = repo.currentUserId;
    final other = session.initiatorId == me
        ? session.participants
              .where((p) => p.userId != me)
              .map((p) => p.userId)
              .firstOrNull
        : session.initiatorId;
    await _initEngine(
      session,
      peerUserId: other,
      isCaller: session.initiatorId == me,
    );
  }

  Future<void> _startVoiceCall(String targetUserId, {String? title}) async {
    setState(() => _isStarting = true);
    try {
      final repo = ref.read(callsRepositoryProvider);
      final callId = await repo.startCall(
        callType: 'voice',
        participantIds: [targetUserId],
        title: title,
      );
      if (callId == null) return;
      final session = await repo.getCallSession(callId);
      if (session != null && mounted) {
        await _initEngine(session, peerUserId: targetUserId, isCaller: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start voice call: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isStarting = false);
    }
  }

  Future<void> _initEngine(
    CallSession session, {
    String? peerUserId,
    required bool isCaller,
  }) async {
    await _engine?.dispose();
    await _sessionSub?.cancel();
    await _connSub?.cancel();
    _durationTimer?.cancel();

    final repo = ref.read(callsRepositoryProvider);
    final engine = WebRtcCallEngine(
      callsRepo: repo,
      callId: session.id,
      withVideo: false,
      peerUserId: peerUserId,
    );

    setState(() {
      _engine = engine;
      _activeSession = session;
      _connectionStatus = isCaller ? 'Calling...' : 'Connecting...';
      _elapsed = Duration.zero;
    });

    _connSub = engine.connectionStateStream.listen((state) {
      if (mounted) setState(() => _connectionStatus = state);
    });

    await engine.initialize(isCaller: isCaller);

    _sessionSub = repo.watchCallSession(session.id).listen((updated) {
      if (!mounted || updated == null) return;
      setState(() => _activeSession = updated);
      if (updated.status == 'active' && _durationTimer == null) {
        _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) {
            setState(() => _elapsed += const Duration(seconds: 1));
          }
        });
      } else if (updated.status == 'ended' ||
          updated.status == 'declined' ||
          updated.status == 'missed') {
        unawaited(_cleanupLocalCall());
      }
    });
  }

  Future<void> _endActiveCall() async {
    final session = _activeSession;
    await _cleanupLocalCall();
    if (session != null) {
      await ref.read(callsRepositoryProvider).endCall(session.id);
      ref.invalidate(callHistoryProvider('voice'));
    }
  }

  Future<void> _cleanupLocalCall() async {
    _durationTimer?.cancel();
    _durationTimer = null;
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _connSub?.cancel();
    _connSub = null;
    await _engine?.dispose();
    if (mounted) {
      setState(() {
        _engine = null;
        _activeSession = null;
        _connectionStatus = 'Idle';
        _elapsed = Duration.zero;
      });
    }
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final users = ref.watch(allUsersProvider).valueOrNull ?? [];
    final presenceMap = ref.watch(presenceMapProvider).valueOrNull ?? {};
    final historyAsync = ref.watch(callHistoryProvider('voice'));
    final theme = Theme.of(context);

    if (_activeSession != null && _engine != null) {
      return _buildActiveCallView(theme);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Voice Calls'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              ref.invalidate(allUsersProvider);
              ref.invalidate(callHistoryProvider('voice'));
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
                Text(
                  'Start a Voice Call',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                if (users.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('No registered contacts available.'),
                    ),
                  )
                else
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: users
                        .map(
                          (u) => _buildUserCallTile(
                            theme,
                            u,
                            presenceMap[u.id]?.isOnline ?? false,
                          ),
                        )
                        .toList(),
                  ),
                const SizedBox(height: 28),
                Text(
                  'Recent & Missed Voice Calls',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                historyAsync.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (e, _) => Text('Unable to load history: $e'),
                  data: (calls) {
                    if (calls.isEmpty) {
                      return const Card(
                        child: Padding(
                          padding: EdgeInsets.all(18),
                          child: Text('No voice call history yet.'),
                        ),
                      );
                    }
                    return Column(
                      children: calls.map((c) {
                        final missed =
                            c.status == 'missed' || c.status == 'declined';
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: missed
                                  ? Colors.red.withValues(alpha: 0.14)
                                  : theme.colorScheme.primaryContainer,
                              child: Icon(
                                missed
                                    ? Icons.call_missed_rounded
                                    : Icons.call_rounded,
                                color: missed
                                    ? Colors.redAccent
                                    : theme.colorScheme.primary,
                              ),
                            ),
                            title: Text(
                              c.title ?? c.initiatorName ?? 'Voice Call',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: Text(
                              '${c.status.toUpperCase()} • ${DateFormat.MMMd().add_jm().format(c.startedAt.toLocal())}',
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.call_rounded),
                              tooltip: 'Call again',
                              onPressed: () {
                                final me = ref
                                    .read(callsRepositoryProvider)
                                    .currentUserId;
                                final peer = c.initiatorId == me
                                    ? c.participants
                                          .where((p) => p.userId != me)
                                          .map((p) => p.userId)
                                          .firstOrNull
                                    : c.initiatorId;
                                if (peer != null) {
                                  _startVoiceCall(peer, title: c.title);
                                }
                              },
                            ),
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

  Widget _buildUserCallTile(ThemeData theme, UserProfile u, bool isOnline) {
    return SizedBox(
      width: 260,
      child: Card(
        child: ListTile(
          leading: Stack(
            children: [
              CircleAvatar(
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Text(
                  u.displayName.isNotEmpty
                      ? u.displayName[0].toUpperCase()
                      : 'U',
                ),
              ),
              if (isOnline)
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Container(
                    width: 10,
                    height: 10,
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
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          subtitle: Text(isOnline ? 'Online' : u.publicId),
          trailing: IconButton(
            icon: const Icon(Icons.call_rounded, color: AppColors.primary),
            onPressed: _isStarting
                ? null
                : () => _startVoiceCall(u.id, title: u.displayName),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveCallView(ThemeData theme) {
    final session = _activeSession!;
    final engine = _engine!;
    final peerName = session.title ?? session.initiatorName ?? 'Voice Call';

    return Scaffold(
      backgroundColor: AppColors.primaryDark,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Spacer(),
              CircleAvatar(
                radius: 56,
                backgroundColor: AppColors.accentAmber,
                child: Text(
                  peerName.isNotEmpty ? peerName[0].toUpperCase() : 'C',
                  style: const TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.w900,
                    color: Colors.black,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                peerName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                session.status == 'active'
                    ? '${_formatDuration(_elapsed)} • $_connectionStatus'
                    : _connectionStatus,
                style: const TextStyle(color: Color(0xFFA3C6B9), fontSize: 16),
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _callControlButton(
                    icon: engine.isMuted
                        ? Icons.mic_off_rounded
                        : Icons.mic_rounded,
                    label: engine.isMuted ? 'Unmute' : 'Mute',
                    active: engine.isMuted,
                    onTap: () {
                      engine.toggleMute();
                      setState(() {});
                    },
                  ),
                  const SizedBox(width: 24),
                  _callControlButton(
                    icon: engine.isSpeakerOn
                        ? Icons.volume_up_rounded
                        : Icons.hearing_rounded,
                    label: 'Speaker',
                    active: engine.isSpeakerOn,
                    onTap: () async {
                      await engine.toggleSpeaker();
                      setState(() {});
                    },
                  ),
                  const SizedBox(width: 24),
                  _callControlButton(
                    icon: Icons.call_end_rounded,
                    label: 'End',
                    backgroundColor: Colors.redAccent,
                    onTap: _endActiveCall,
                  ),
                ],
              ),
              const SizedBox(height: 48),
            ],
          ),
        ),
      ),
    );
  }

  Widget _callControlButton({
    required IconData icon,
    required String label,
    bool active = false,
    Color? backgroundColor,
    required VoidCallback onTap,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(32),
          child: CircleAvatar(
            radius: 30,
            backgroundColor:
                backgroundColor ??
                (active
                    ? AppColors.accentAmber
                    : Colors.white.withValues(alpha: 0.16)),
            child: Icon(
              icon,
              color: backgroundColor == null && active
                  ? Colors.black
                  : Colors.white,
              size: 28,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ],
    );
  }
}
