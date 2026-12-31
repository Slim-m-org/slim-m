// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a voice channel's page shows for the stage `VoiceScreen` decided on:
/// the call, a join under way, a prompt before one, or the page after it.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/voice_flags.dart';
import 'voice_in_call.dart';
import 'voice_join_preview.dart';
import 'voice_left_page.dart';

/// The stage of a page whose call is not up.
String voiceWaitingStage({
  required bool elsewhere,
  required bool connecting,
  required bool checking,
  required bool busyElsewhere,
  required bool looking,
  required bool switchPressed,
  required bool attempted,
  required bool asks,
}) {
  if (elsewhere) return 'elsewhere';
  if (connecting || (checking && !busyElsewhere)) return 'connecting';
  if (asks) return 'ask';
  // Arriving to read or look shows the page; only a press on its Join asks to switch.
  if (busyElsewhere && (!looking || switchPressed)) return 'switch';
  return attempted ? 'left' : 'joining';
}

class VoiceStageView extends StatelessWidget {
  const VoiceStageView({
    super.key,
    required this.stage,
    required this.channelId,
    required this.isDm,
    required this.voice,
    required this.connectingHere,
    required this.elsewhereChannelId,
    required this.cameToRead,
    required this.errorMessage,
    required this.canRetry,
    required this.holdMessage,
    required this.switchBusy,
    required this.onCancelJoin,
    required this.onJoinHere,
    required this.onCancelJoinHere,
    required this.onSwitch,
    required this.onCancelSwitch,
    required this.onJoinMuted,
    required this.onJoinNormal,
    required this.onRejoin,
    required this.onStopWaiting,
  });

  /// `call`, `connecting`, `joining`, `elsewhere`, `ask`, `switch` or `left`.
  final String stage;
  final String channelId;
  final bool isDm;
  final VoiceFlags voice;
  final bool connectingHere;

  /// Set whenever [stage] is `elsewhere`.
  final String? elsewhereChannelId;
  final bool cameToRead;
  final String? errorMessage;
  final bool canRetry;

  /// Why the join asked for on a prompt was not made, or not yet.
  final String? holdMessage;
  final bool switchBusy;
  final VoidCallback onCancelJoin;
  final VoidCallback onJoinHere;
  final VoidCallback onCancelJoinHere;
  final VoidCallback onSwitch;
  final VoidCallback? onCancelSwitch;
  final void Function({bool withMic}) onJoinMuted;

  /// The person agrees to a call that is not encrypted, where they have to be asked.
  final VoidCallback onJoinNormal;
  final VoidCallback onRejoin;
  final VoidCallback? onStopWaiting;

  @override
  Widget build(BuildContext context) => AppFadeIn(
    // 'joining' reads as 'connecting' here, so a fresh arrival never fades through a stage nobody would see.
    key: ValueKey('voice-${stage == 'joining' ? 'connecting' : stage}'),
    child: switch (stage) {
      'call' => VoiceInCall(channelId: channelId, isDm: isDm),
      // A rejoin in progress never reaches here: it maps to 'call' above, with its own overlay instead of this full-screen spinner.
      'connecting' || 'joining' => VoiceConnecting(
        channelId: channelId,
        negotiating: connectingHere,
        onCancel: onCancelJoin,
      ),
      'elsewhere' => VoiceJoinHerePrompt(
        elsewhereChannelId: elsewhereChannelId!,
        onJoin: onJoinHere,
        onCancel: onCancelJoinHere,
      ),
      'ask' => VoiceAskFirstPrompt(
        onJoin: onJoinNormal,
        onCancel: onCancelJoin,
        errorMessage: holdMessage,
      ),
      'switch' => VoiceSwitchPrompt(
        onSwitch: onSwitch,
        errorMessage: holdMessage,
        busy: switchBusy,
        onCancel: onCancelSwitch,
      ),
      _ => VoiceLeftPage(
        channelId: channelId,
        isDm: isDm,
        voice: voice,
        cameToRead: cameToRead,
        errorMessage: errorMessage,
        canRetry: canRetry,
        onJoin: onJoinMuted,
        onRejoin: onRejoin,
        onStopWaiting: onStopWaiting,
      ),
    },
  );
}
