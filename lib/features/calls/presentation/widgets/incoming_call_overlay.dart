import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/route_names.dart';
import '../../../../core/theme/app_colors.dart';
import '../../data/calls_repository.dart';
import '../../models/call_session.dart';

/// Displays an interactive incoming call banner whenever another registered
/// user initiates a Voice, Video, or Group call to the authenticated user.
class IncomingCallOverlay extends ConsumerWidget {
  const IncomingCallOverlay({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final incomingAsync = ref.watch(incomingCallProvider);
    final call = incomingAsync.valueOrNull;
    if (call == null) return const SizedBox.shrink();

    final isVideo = call.callType == 'video';
    final isGroup = call.callType == 'group';
    final label = isGroup
        ? 'Incoming Group Call'
        : isVideo
        ? 'Incoming Video Call'
        : 'Incoming Voice Call';

    return Material(
      color: Colors.transparent,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.primaryDark,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.accentAmber, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: AppColors.accentAmber,
              child: Icon(
                isGroup
                    ? Icons.groups_rounded
                    : isVideo
                    ? Icons.videocam_rounded
                    : Icons.call_rounded,
                color: Colors.black,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      color: AppColors.accentAmber,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    call.title ?? call.initiatorName ?? 'Registered Member',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.call_end_rounded, size: 18),
              label: const Text('Decline'),
              onPressed: () async {
                await ref
                    .read(callsRepositoryProvider)
                    .respondToCall(call.id, accept: false);
                ref.invalidate(incomingCallProvider);
              },
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.success,
                foregroundColor: Colors.white,
              ),
              icon: Icon(
                isVideo ? Icons.videocam_rounded : Icons.call_rounded,
                size: 18,
              ),
              label: const Text('Accept'),
              onPressed: () => _acceptCall(context, ref, call),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _acceptCall(
    BuildContext context,
    WidgetRef ref,
    CallSession call,
  ) async {
    await ref
        .read(callsRepositoryProvider)
        .respondToCall(
          call.id,
          accept: true,
          withCamera: call.callType == 'video' || call.callType == 'group',
        );
    ref.invalidate(incomingCallProvider);
    if (!context.mounted) return;
    if (call.callType == 'video') {
      context.go('${RouteNames.videoCalls}?callId=${call.id}');
    } else if (call.callType == 'group') {
      context.go('${RouteNames.groupCalls}?callId=${call.id}');
    } else {
      context.go('${RouteNames.voiceCalls}?callId=${call.id}');
    }
  }
}
