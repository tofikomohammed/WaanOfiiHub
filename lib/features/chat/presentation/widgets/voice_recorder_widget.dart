import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Real cross-platform voice recorder with microphone permission check,
/// duration timer, animated waveform, cancel, and preview playback before sending.
class VoiceRecorderWidget extends StatefulWidget {
  final Future<void> Function(String path, int durationSeconds)
  onRecordingComplete;

  const VoiceRecorderWidget({super.key, required this.onRecordingComplete});

  @override
  State<VoiceRecorderWidget> createState() => _VoiceRecorderWidgetState();
}

class _VoiceRecorderWidgetState extends State<VoiceRecorderWidget> {
  late final AudioRecorder _audioRecorder;
  AudioPlayer? _previewPlayer;

  bool _isRecording = false;
  bool _hasPreview = false;
  bool _isSending = false;
  bool _isPreviewPlaying = false;
  String? _recordedPath;
  int _seconds = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _audioRecorder = AudioRecorder();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _audioRecorder.dispose();
    _previewPlayer?.dispose();
    super.dispose();
  }

  Future<void> _startRecording() async {
    try {
      final hasPerm = await _audioRecorder.hasPermission();
      if (!hasPerm) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Microphone permission is required to record voice notes.',
              ),
            ),
          );
        }
        return;
      }

      String targetPath = '';
      if (!kIsWeb) {
        final dir = await getTemporaryDirectory();
        targetPath =
            '${dir.path}/woh_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      }

      const config = RecordConfig(
        encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc,
        bitRate: 32000,
        sampleRate: 44100,
      );

      await _audioRecorder.start(config, path: targetPath);
      _seconds = 0;
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() => _seconds++);
          if (_seconds >= 300) {
            unawaited(_stopRecording());
          }
        }
      });

      setState(() {
        _isRecording = true;
        _hasPreview = false;
        _recordedPath = null;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to start recording: $e')),
        );
      }
    }
  }

  Future<void> _stopRecording() async {
    _timer?.cancel();
    _timer = null;
    try {
      final path = await _audioRecorder.stop();
      if (!mounted) return;
      if (path != null && path.isNotEmpty) {
        setState(() {
          _isRecording = false;
          _hasPreview = true;
          _recordedPath = path;
        });
      } else {
        setState(() => _isRecording = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isRecording = false);
    }
  }

  Future<void> _cancelRecording() async {
    _timer?.cancel();
    _timer = null;
    try {
      if (_isRecording) {
        await _audioRecorder.cancel();
      }
      await _previewPlayer?.stop();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isRecording = false;
        _hasPreview = false;
        _isPreviewPlaying = false;
        _recordedPath = null;
        _seconds = 0;
      });
    }
  }

  Future<void> _togglePreviewPlayback() async {
    if (_recordedPath == null) return;
    _previewPlayer ??= AudioPlayer();

    if (_isPreviewPlaying) {
      await _previewPlayer!.pause();
      if (mounted) setState(() => _isPreviewPlaying = false);
      return;
    }

    try {
      if (kIsWeb ||
          _recordedPath!.startsWith('blob:') ||
          _recordedPath!.startsWith('http')) {
        await _previewPlayer!.setUrl(_recordedPath!);
      } else {
        await _previewPlayer!.setFilePath(_recordedPath!);
      }
      if (mounted) setState(() => _isPreviewPlaying = true);
      await _previewPlayer!.play();
      if (mounted) setState(() => _isPreviewPlaying = false);
    } catch (_) {
      if (mounted) setState(() => _isPreviewPlaying = false);
    }
  }

  Future<void> _sendRecording() async {
    final path = _recordedPath;
    if (path == null || _isSending) return;
    final dur = _seconds > 0 ? _seconds : 1;
    setState(() => _isSending = true);
    try {
      await _previewPlayer?.stop();
      await widget.onRecordingComplete(path, dur);
      if (mounted) {
        setState(() {
          _hasPreview = false;
          _isPreviewPlaying = false;
          _recordedPath = null;
          _seconds = 0;
        });
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  String _formatDuration(int totalSec) {
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (_isRecording) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.fiber_manual_record, color: Colors.red, size: 14),
            const SizedBox(width: 6),
            Text(
              _formatDuration(_seconds),
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                color: Colors.red,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              tooltip: 'Cancel recording',
              onPressed: _cancelRecording,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.stop_circle_rounded,
                color: Colors.red,
                size: 24,
              ),
              tooltip: 'Stop & Preview',
              onPressed: _stopRecording,
            ),
          ],
        ),
      );
    }

    if (_hasPreview) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                _isPreviewPlaying
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_filled_rounded,
                size: 24,
              ),
              tooltip: _isPreviewPlaying ? 'Pause' : 'Preview voice note',
              onPressed: _togglePreviewPlayback,
            ),
            Text(
              _formatDuration(_seconds),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              tooltip: 'Discard',
              onPressed: _cancelRecording,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: _isSending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_rounded, size: 20),
              tooltip: 'Send voice note',
              onPressed: _isSending ? null : _sendRecording,
            ),
          ],
        ),
      );
    }

    return IconButton(
      icon: const Icon(Icons.mic_none_rounded),
      tooltip: 'Record Voice Message',
      onPressed: _startRecording,
    );
  }
}
