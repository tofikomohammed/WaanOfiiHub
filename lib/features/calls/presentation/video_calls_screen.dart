import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:intl/intl.dart';

import '../../../core/models/user_profile.dart';
import '../../../core/theme/app_colors.dart';
import '../../chat/data/presence_service.dart';
import '../../profile/data/profile_repository.dart';
import '../data/calls_repository.dart';
import '../data/webrtc_service.dart';
import '../models/call_session.dart';

class VideoCallsScreen extends ConsumerStatefulWidget {
  final String? initialCallId;
  final String? initialPeerId;

  const VideoCallsScreen({super.key, this.initialCallId, this.initialPeerId});

  @override
  ConsumerState<VideoCallsScreen> createState() => _VideoCallsScreenState();
}

class _VideoCallsScreenState extends ConsumerState<VideoCallsScreen> {
  WebRtcCallEngine? _engine;
  CallSession? _activeSession;
  String _connectionStatus = 'Idle';
  Duration _elapsed = Duration.zero;
  Timer? _durationTimer;
  StreamSubscription<CallSession?>? _sessionSub;
  StreamSubscription<String>? _connSub;
  StreamSubscription<Map<String, RTCVideoRenderer>>? _remoteSub;
  bool _isStarting = false;
  bool _isFullscreen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.initialCallId != null && widget.initialCallId!.isNotEmpty) {
        unawaited(_attachToExistingCall(widget.initialCallId!));
      } else if (widget.initialPeerId != null &&
          widget.initialPeerId!.isNotEmpty) {
        unawaited(_startVideoCall(widget.initialPeerId!));
      }
    });
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _sessionSub?.cancel();
    _connSub?.cancel();
    _remoteSub?.cancel();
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

  Future<void> _startVideoCall(String targetUserId, {String? title}) async {
    setState(() => _isStarting = true);
    try {
      final repo = ref.read(callsRepositoryProvider);
      final callId = await repo.startCall(
        callType: 'video',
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
          SnackBar(content: Text('Could not start video call: $e')),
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
    await _remoteSub?.cancel();
    _durationTimer?.cancel();

    final repo = ref.read(callsRepositoryProvider);
    final engine = WebRtcCallEngine(
      callsRepo: repo,
      callId: session.id,
      withVideo: true,
      peerUserId: peerUserId,
    );

    setState(() {
      _engine = engine;
      _activeSession = session;
      _connectionStatus = isCaller ? 'Ringing...' : 'Connecting...';
      _elapsed = Duration.zero;
    });

    _connSub = engine.connectionStateStream.listen((state) {
      if (mounted) setState(() => _connectionStatus = state);
    });
    _remoteSub = engine.remoteRenderersStream.listen((_) {
      if (mounted) setState(() {});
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
      ref.invalidate(callHistoryProvider('video'));
    }
  }

  Future<void> _cleanupLocalCall() async {
    _durationTimer?.cancel();
    _durationTimer = null;
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _connSub?.cancel();
    _connSub = null;
    await _remoteSub?.cancel();
    _remoteSub = null;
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
    final historyAsync = ref.watch(callHistoryProvider('video'));
    final theme = Theme.of(context);

    if (_activeSession != null && _engine != null) {
      return _buildActiveVideoStage(theme);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Video Calls'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              ref.invalidate(allUsersProvider);
              ref.invalidate(callHistoryProvider('video'));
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
                  'Start a Video Call',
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
                          (u) => _buildUserVideoTile(
                            theme,
                            u,
                            presenceMap[u.id]?.isOnline ?? false,
                          ),
                        )
                        .toList(),
                  ),
                const SizedBox(height: 28),
                Text(
                  'Recent Video Calls',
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
                          child: Text('No video call history yet.'),
                        ),
                      );
                    }
                    return Column(
                      children: calls.map((c) {
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor:
                                  theme.colorScheme.primaryContainer,
                              child: Icon(
                                Icons.videocam_rounded,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                            title: Text(
                              c.title ?? c.initiatorName ?? 'Video Call',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: Text(
                              '${c.status.toUpperCase()} • ${DateFormat.MMMd().add_jm().format(c.startedAt.toLocal())}',
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.videocam_rounded),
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
                                  _startVideoCall(peer, title: c.title);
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

  Widget _buildUserVideoTile(ThemeData theme, UserProfile u, bool isOnline) {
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
            icon: const Icon(Icons.videocam_rounded, color: AppColors.primary),
            onPressed: _isStarting
                ? null
                : () => _startVideoCall(u.id, title: u.displayName),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveVideoStage(ThemeData theme) {
    final session = _activeSession!;
    final engine = _engine!;
    final remoteRenderer = engine.remoteRenderers.values.firstOrNull;
    final peerName = session.title ?? session.initiatorName ?? 'Video Call';

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            // Fullscreen Remote Video (or Waiting state)
            Positioned.fill(
              child: remoteRenderer != null
                  ? RTCVideoView(
                      remoteRenderer,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    )
                  : Container(
                      color: AppColors.primaryDark,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircleAvatar(
                              radius: 44,
                              backgroundColor: AppColors.accentAmber,
                              child: Icon(
                                Icons.videocam_rounded,
                                size: 40,
                                color: Colors.black,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              peerName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _connectionStatus,
                              style: const TextStyle(color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),

            // Top Status Bar
            if (!_isFullscreen)
              Positioned(
                top: 16,
                left: 16,
                right: 16,
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock_rounded,
                            color: AppColors.success,
                            size: 14,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '$peerName • ${session.status == 'active' ? _formatDuration(_elapsed) : _connectionStatus}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black54,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.fullscreen_rounded),
                      onPressed: () => setState(() => _isFullscreen = true),
                    ),
                  ],
                ),
              )
            else
              Positioned(
                top: 16,
                right: 16,
                child: IconButton(
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.fullscreen_exit_rounded),
                  onPressed: () => setState(() => _isFullscreen = false),
                ),
              ),

            // Local Picture-in-Picture Camera Preview
            Positioned(
              right: 16,
              bottom: 100,
              child: Container(
                width: 120,
                height: 170,
                decoration: BoxDecoration(
                  color: Colors.grey.shade900,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white38, width: 1.5),
                ),
                clipBehavior: Clip.antiAlias,
                child: engine.isCameraOn
                    ? RTCVideoView(
                        engine.localRenderer,
                        mirror: true,
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      )
                    : const Center(
                        child: Icon(
                          Icons.videocam_off_rounded,
                          color: Colors.white54,
                        ),
                      ),
              ),
            ),

            // Bottom Control Bar
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: engine.isCameraOn
                        ? Colors.white24
                        : AppColors.accentAmber,
                    child: IconButton(
                      icon: Icon(
                        engine.isCameraOn
                            ? Icons.videocam_rounded
                            : Icons.videocam_off_rounded,
                        color: engine.isCameraOn ? Colors.white : Colors.black,
                      ),
                      onPressed: () async {
                        await engine.toggleCamera();
                        setState(() {});
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: engine.isMuted
                        ? AppColors.accentAmber
                        : Colors.white24,
                    child: IconButton(
                      icon: Icon(
                        engine.isMuted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        color: engine.isMuted ? Colors.black : Colors.white,
                      ),
                      onPressed: () {
                        engine.toggleMute();
                        setState(() {});
                      },
                    ),
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(width: 16),
                    CircleAvatar(
                      radius: 26,
                      backgroundColor: Colors.white24,
                      child: IconButton(
                        icon: const Icon(
                          Icons.cameraswitch_rounded,
                          color: Colors.white,
                        ),
                        onPressed: () => engine.switchCamera(),
                      ),
                    ),
                  ],
                  const SizedBox(width: 16),
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: Colors.redAccent,
                    child: IconButton(
                      icon: const Icon(
                        Icons.call_end_rounded,
                        color: Colors.white,
                      ),
                      onPressed: _endActiveCall,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
