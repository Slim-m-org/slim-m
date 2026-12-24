// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One screen share's stage tile, with the controls bound to its sharer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/call_share_memory.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'fullscreen_video_overlay.dart';
import 'screen_share_stage.dart';
import 'share_stage_controls.dart';
import 'stream_quality_chip.dart';
import 'stream_quality_row.dart';
import 'stream_volume_pill.dart';
import 'video_codec_indicator.dart';

/// The strip's inline volume for [sharer]'s share.
Widget shareStripVolume(
  VoiceParticipant sharer,
  VoiceController controller,
  ValueChanged<bool> hold,
) => StreamVolumePill(
  identity: sharer.identity,
  controller: controller,
  onHold: hold,
);

/// The strip's live quality chip for [sharer]'s share.
Widget shareStripQuality(
  VoiceParticipant sharer,
  VoiceController controller,
  ValueChanged<bool> hold,
) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    VideoCodecIndicator(
      sampler: controller.callStats,
      identity: sharer.identity,
      local: false,
    ),
    StreamQualityChip(
      sampler: controller.callStats,
      identity: sharer.identity,
      onHold: hold,
    ),
  ],
);

/// The strip's encode indicator for our own share.
Widget shareStripEncode(VoiceParticipant sharer, VoiceController controller) =>
    VideoCodecIndicator(
      sampler: controller.callStats,
      identity: sharer.identity,
      local: true,
    );

/// One share's stage tile, with the opt-out and focus controls bound to it.
Widget shareStageTile(
  BuildContext context,
  VoiceParticipant sharer,
  VoiceController controller, {
  VoidCallback? onStopWatching,
  VoidCallback? onFocus,
  bool focused = false,
  bool showCaption = true,
  List<Widget> Function(VoidCallback close)? personItems,
  VoidCallback? onStopSharing,
}) {
  return _stageTile(
    context,
    sharer,
    controller,
    onStopWatching: onStopWatching,
    onFocus: onFocus,
    focused: focused,
    showCaption: showCaption,
    personItems: personItems,
    onStopSharing: onStopSharing,
  );
}

Widget _stageTile(
  BuildContext context,
  VoiceParticipant sharer,
  VoiceController controller, {
  VoidCallback? onStopWatching,
  VoidCallback? onFocus,
  bool focused = false,
  bool showCaption = true,
  List<Widget> Function(VoidCallback close)? personItems,
  VoidCallback? onStopSharing,
}) => ScreenShareStage(
  // Keyed by sharer so a refocus builds a new stage, which starts at fit.
  key: ValueKey('share-stage-${sharer.identity}'),
  sharerName: sharer.name,
  surface: sharer.shareSurface,
  voiceRing: sharer.isLocal
      ? null
      : _SharerVoiceRing(identity: sharer.identity, name: sharer.name),
  isLocal: sharer.isLocal,
  sharerMuted: !sharer.isLocal && sharer.isMuted,
  popOutIdentity: sharer.identity,
  annotateSharerId: sharer.isLocal ? null : sharer.identity,
  previewMarksOf: sharer.isLocal ? sharer.identity : null,
  onStopWatching: onStopWatching,
  onFocus: onFocus,
  focused: focused,
  showCaption: showCaption,
  personItems: personItems,
  onStopSharing: onStopSharing,
  streamVolume:
      !sharer.isLocal && controller.volumes.hasScreenAudio(sharer.identity)
      ? streamVolumeSlider(sharer.identity, controller)
      : null,
  stripVolume:
      !sharer.isLocal && controller.volumes.hasScreenAudio(sharer.identity)
      ? (hold) => shareStripVolume(sharer, controller, hold)
      : null,
  stripQuality: sharer.isLocal
      ? (_) => shareStripEncode(sharer, controller)
      : (hold) => shareStripQuality(sharer, controller, hold),
  quality: sharer.isLocal
      ? null
      : StreamQualityRow(
          sampler: controller.callStats,
          identity: sharer.identity,
          source: CallStatsSource.screenShare,
        ),
  onExpand: () => showFullscreenVideo(
    context,
    identity: sharer.identity,
    label: sharer.isLocal
        ? localShareNoun(
            ProviderScope.containerOf(
              context,
              listen: false,
            ).read(localShareSourceProvider),
          )
        : participantShareLabel(sharer),
    kind: FullscreenVideoKind.screenShare,
  ),
  child: controller.screenShareViewFor(sharer.identity),
);

/// A sharer has no tile of their own, so their share lights up while they talk, as a tile would.
class _SharerVoiceRing extends ConsumerWidget {
  const _SharerVoiceRing({required this.identity, required this.name});

  final String identity;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(participantSpeakingProvider(identity))) {
      return const SizedBox.shrink();
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      label: '$name is speaking',
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: tokens.accent, width: 2),
            borderRadius: BorderRadius.circular(AppRadii.card),
          ),
        ),
      ),
    );
  }
}
