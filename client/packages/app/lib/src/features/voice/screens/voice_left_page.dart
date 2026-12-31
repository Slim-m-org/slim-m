// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call page while nobody here is in its call: after a hang-up, a join that failed, or one that waits for the server.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../canvas/providers/canvas_entry.dart' show canvasEntryProvider;
import '../../canvas/screens/canvas_pane.dart' show canvasOpenProvider;
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'voice_idle/voice_channel_idle.dart';
import 'voice_join_preview.dart';

class VoiceLeftPage extends ConsumerWidget {
  const VoiceLeftPage({
    super.key,
    required this.channelId,
    required this.isDm,
    required this.voice,
    required this.cameToRead,
    required this.errorMessage,
    required this.canRetry,
    required this.onJoin,
    required this.onRejoin,
    required this.onStopWaiting,
  });

  final String channelId;
  final bool isDm;
  final VoiceFlags voice;

  /// Arrived for the chat, so a call never joined is no call that was left.
  final bool cameToRead;
  final String? errorMessage;
  final bool canRetry;

  final void Function({bool withMic}) onJoin;

  /// A direct message's own way back into its call.
  final VoidCallback onRejoin;

  /// Ends the wait for a server that is away; null while nothing waits.
  final VoidCallback? onStopWaiting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recap = recapForChannel(voice, channelId);
    if (isDm) {
      return VoiceRejoinScreen(
        channelId: channelId,
        isDm: true,
        // Only a hang-up sets justLeftChannelId.
        wasInCall: !cameToRead || voice.justLeftChannelId == channelId,
        errorMessage: errorMessage,
        canRetry: canRetry,
        endedElsewhere: voice.endedElsewhere,
        onRetry: onRejoin,
        recap: recap,
      );
    }
    final controller = ref.read(voiceControllerProvider.notifier);
    return VoiceChannelIdle(
      channelId: channelId,
      errorMessage: errorMessage,
      canRetry: canRetry,
      endedElsewhere: voice.endedElsewhere,
      recap: recap,
      onJoin: onJoin,
      onJoinWithMic: () => onJoin(withMic: true),
      // Whichever join failed, a tap here or the automatic one on arrival.
      onRetry: () => onJoin(withMic: !controller.lastJoinMuted),
      onStopWaiting: onStopWaiting,
      onOpenCanvas: ref.watch(canvasEntryProvider(channelId))
          ? () => ref.read(canvasOpenProvider.notifier).state = channelId
          : null,
    );
  }
}
