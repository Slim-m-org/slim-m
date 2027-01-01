// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call's identity strip: where it is, which mode, how many and how long.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../channels/providers/channel_by_id_provider.dart';
import '../../connection/providers/connection_report.dart';
import '../providers/call_audio.dart';
import '../providers/call_mark_chip.dart';
import '../providers/call_privacy.dart';
import '../providers/dm_call_ring_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_ping.dart';
import 'call_mark_chip.dart';
import 'call_duration.dart';
import 'call_privacy_mark.dart';
import 'voice_ping_readout.dart';

/// Channel name, then [mode] when the canvas is open, then count and timer.
///
/// Both the call stage and the canvas pane draw this, so a call reads the same
/// wherever it is shown. Count and timer are micro mono with tabular figures
/// so the digits do not move as the timer runs.
class CallHeaderLine extends ConsumerWidget {
  const CallHeaderLine({
    super.key,
    required this.channelId,
    this.mode,
    this.leading,
    this.stacked = false,
    this.showTitle = true,
  });

  /// False where the channel's name already sits in a header above.
  final bool showTitle;

  /// The facts under the title rather than beside it, where a row of
  /// controls leaves the title too little width for both.
  final bool stacked;

  final String channelId;
  final String? mode;
  final Widget? leading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final voice = ref.watch(voiceFlagsProvider);
    final count = ref.watch(voiceParticipantsProvider.select((p) => p.length));
    final calling = ref.watch(
      dmCallRingControllerProvider.select((s) => s.isCallingFrom(channelId)),
    );
    final name = ref.watch(channelByIdProvider(channelId)).valueOrNull?.name;
    final inThisCall = voice.channelId == channelId;
    final title = [if (name != null && name.isNotEmpty) name, ?mode].join(', ');
    final facts = AppText.micro.copyWith(
      color: tokens.textSecondary,
      fontFamily: AppFonts.mono,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final titleText = Semantics(
      container: true,
      header: true,
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppText.body.copyWith(
          color: tokens.textPrimary,
          fontWeight: AppWeights.medium,
        ),
      ),
    );
    final live = inThisCall && voice.state == VoiceSessionState.connected;
    final factsRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (ref.watch(
          channelCallPrivacyProvider(channelId).select((p) => p.isEncrypted),
        )) ...[
          CallPrivacyMark(channelId: channelId),
          const SizedBox(width: AppSpacing.s8),
        ],
        Text(calling ? 'Calling…' : '$count in call', style: facts),
        if (voice.connectedAt != null) ...[
          Text(' · ', style: facts),
          CallDuration(since: voice.connectedAt!, style: facts),
        ],
        if (ref.watch(voicePingProvider) != null) ...[
          Text(' · ', style: facts),
          VoicePingReadout(
            style: facts,
            channelId: channelId,
            routeConcern:
                live &&
                ref.watch(
                  connectionStatusProvider.select((s) => s.concern != null),
                ),
          ),
        ],
        if (ref.watch(_transcribed(channelId))) ...[
          Text(' · ', style: facts),
          CallTranscribedMark(channelId: channelId),
        ],
        if (ref.watch(callMarkChipProvider(channelId)) != null) ...[
          Text(' · ', style: facts),
          Flexible(
            child: CallMarkChipView(
              channelId: channelId,
              style: AppText.micro.copyWith(color: tokens.textSecondary),
            ),
          ),
        ],
      ],
    );
    if (!showTitle) return live ? factsRow : const SizedBox.shrink();
    if (stacked) {
      return Row(
        children: [
          ?leading,
          Expanded(
            // Scales down in height at large text; the title ellipsizes at the width, never shrinks.
            child: LayoutBuilder(
              builder: (context, box) => FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      titleText,
                      if (live)
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: factsRow,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        ?leading,
        Flexible(child: titleText),
        if (live) ...[const SizedBox(width: AppSpacing.s12), factsRow],
      ],
    );
  }
}

bool _isTranscribed(CallAudioModel model) {
  final session = model.session;
  return session != null && session.isOn && session.isServerTranscript;
}

ProviderListenable<bool> _transcribed(String channelId) =>
    callAudioProvider(channelId).select(_isTranscribed);

/// A recording light rather than a banner: the words are a hover away. Empty while off.
class CallTranscribedMark extends ConsumerWidget {
  const CallTranscribedMark({super.key, required this.channelId});

  final String channelId;

  static const message = 'This call is being transcribed';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(_transcribed(channelId))) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Tooltip(
      message: message,
      child: Icon(
        AppIcons.callAudio,
        key: const Key('call-transcribed-mark'),
        size: 12,
        color: tokens.textSecondary,
      ),
    );
  }
}
