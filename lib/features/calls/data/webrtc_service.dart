import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'calls_repository.dart';

/// Cross-platform WebRTC engine supporting 1-on-1 Voice/Video calls and
/// multi-peer Mesh / SFU room coordination over Supabase Realtime signaling.
class WebRtcCallEngine {
  final CallsRepository _callsRepo;
  final String callId;
  final bool withVideo;
  final String? peerUserId; // null => multi-peer / group room

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final Map<String, RTCVideoRenderer> remoteRenderers = {};
  final Map<String, RTCPeerConnection> _peers = {};
  final Map<String, List<RTCIceCandidate>> _pendingIce = {};

  MediaStream? _localStream;
  StreamSubscription<Map<String, dynamic>>? _signalSub;

  final _remoteStreamsController =
      StreamController<Map<String, RTCVideoRenderer>>.broadcast();
  final _connectionStateController = StreamController<String>.broadcast();

  Stream<Map<String, RTCVideoRenderer>> get remoteRenderersStream =>
      _remoteStreamsController.stream;
  Stream<String> get connectionStateStream => _connectionStateController.stream;

  bool _isMuted = false;
  bool _isCameraOn = false;
  bool _isSpeakerOn = true;
  bool _disposed = false;

  bool get isMuted => _isMuted;
  bool get isCameraOn => _isCameraOn;
  bool get isSpeakerOn => _isSpeakerOn;
  MediaStream? get localStream => _localStream;

  WebRtcCallEngine({
    required this._callsRepo,
    required this.callId,
    required this.withVideo,
    this.peerUserId,
  }) : _isCameraOn = withVideo;

  static const Map<String, dynamic> _rtcConfig = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
    ],
    'sdpSemantics': 'unified-plan',
  };

  Future<void> initialize({required bool isCaller}) async {
    await localRenderer.initialize();

    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': withVideo
          ? {
              'facingMode': 'user',
              'width': {'ideal': 1280},
              'height': {'ideal': 720},
            }
          : false,
    });

    localRenderer.srcObject = _localStream;
    _emitState('Connecting...');

    _signalSub = _callsRepo.watchSignals(callId).listen(_handleSignal);

    if (isCaller && peerUserId != null) {
      await _connectToPeer(peerUserId!, createOffer: true);
    }
  }

  Future<void> connectToGroupPeer(
    String targetUserId, {
    required bool createOffer,
  }) async {
    if (_disposed || _peers.containsKey(targetUserId)) return;
    await _connectToPeer(targetUserId, createOffer: createOffer);
  }

  Future<RTCPeerConnection> _connectToPeer(
    String targetId, {
    required bool createOffer,
  }) async {
    final pc = await createPeerConnection(_rtcConfig);
    _peers[targetId] = pc;

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
      }
    }

    pc.onIceCandidate = (candidate) {
      if (candidate.candidate == null) return;
      unawaited(
        _callsRepo.sendSignal(
          callId: callId,
          recipientId: targetId,
          signalType: 'ice',
          payload: {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        ),
      );
    };

    pc.onTrack = (event) async {
      if (event.streams.isEmpty) return;
      final stream = event.streams.first;
      var renderer = remoteRenderers[targetId];
      if (renderer == null) {
        renderer = RTCVideoRenderer();
        await renderer.initialize();
        remoteRenderers[targetId] = renderer;
      }
      renderer.srcObject = stream;
      if (!_remoteStreamsController.isClosed) {
        _remoteStreamsController.add(Map.of(remoteRenderers));
      }
      _emitState('Connected');
    };

    pc.onConnectionState = (state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _emitState('Connected');
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _emitState('Reconnecting...');
      }
    };

    if (createOffer) {
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      await _callsRepo.sendSignal(
        callId: callId,
        recipientId: targetId,
        signalType: 'offer',
        payload: {'sdp': offer.sdp, 'type': offer.type},
      );
    }

    return pc;
  }

  Future<void> _handleSignal(Map<String, dynamic> signal) async {
    if (_disposed) return;
    final senderId = signal['sender_id'] as String?;
    final type = signal['signal_type'] as String?;
    final payload = signal['payload'] as Map<String, dynamic>? ?? {};
    if (senderId == null || type == null) return;

    if (type == 'offer') {
      final pc =
          _peers[senderId] ??
          await _connectToPeer(senderId, createOffer: false);
      await pc.setRemoteDescription(
        RTCSessionDescription(
          payload['sdp'] as String?,
          payload['type'] as String?,
        ),
      );
      await _flushPendingIce(senderId, pc);
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      await _callsRepo.sendSignal(
        callId: callId,
        recipientId: senderId,
        signalType: 'answer',
        payload: {'sdp': answer.sdp, 'type': answer.type},
      );
    } else if (type == 'answer') {
      final pc = _peers[senderId];
      if (pc == null) return;
      await pc.setRemoteDescription(
        RTCSessionDescription(
          payload['sdp'] as String?,
          payload['type'] as String?,
        ),
      );
      await _flushPendingIce(senderId, pc);
    } else if (type == 'ice') {
      final cand = RTCIceCandidate(
        payload['candidate'] as String?,
        payload['sdpMid'] as String?,
        (payload['sdpMLineIndex'] as num?)?.toInt(),
      );
      final pc = _peers[senderId];
      if (pc == null || (await pc.getRemoteDescription()) == null) {
        _pendingIce.putIfAbsent(senderId, () => []).add(cand);
      } else {
        await pc.addCandidate(cand);
      }
    }
  }

  Future<void> _flushPendingIce(String peerId, RTCPeerConnection pc) async {
    final list = _pendingIce.remove(peerId);
    if (list == null) return;
    for (final c in list) {
      await pc.addCandidate(c);
    }
  }

  void toggleMute() {
    _isMuted = !_isMuted;
    _localStream?.getAudioTracks().forEach((t) {
      t.enabled = !_isMuted;
    });
    unawaited(_callsRepo.updateMyMediaState(callId, isMuted: _isMuted));
  }

  Future<void> toggleCamera() async {
    if (!withVideo) return;
    _isCameraOn = !_isCameraOn;
    _localStream?.getVideoTracks().forEach((t) {
      t.enabled = _isCameraOn;
    });
    await _callsRepo.updateMyMediaState(callId, isCameraOn: _isCameraOn);
  }

  Future<void> switchCamera() async {
    if (kIsWeb || _localStream == null) return;
    final videoTracks = _localStream!.getVideoTracks();
    if (videoTracks.isNotEmpty) {
      await Helper.switchCamera(videoTracks.first);
    }
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    if (!kIsWeb) {
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {}
    }
  }

  void _emitState(String s) {
    if (!_connectionStateController.isClosed) {
      _connectionStateController.add(s);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await _signalSub?.cancel();
    for (final pc in _peers.values) {
      await pc.close();
    }
    _peers.clear();
    _localStream?.getTracks().forEach((t) => t.stop());
    await _localStream?.dispose();
    await localRenderer.dispose();
    for (final r in remoteRenderers.values) {
      await r.dispose();
    }
    remoteRenderers.clear();
    await _remoteStreamsController.close();
    await _connectionStateController.close();
  }
}
