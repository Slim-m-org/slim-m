// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One participant's tile as the call stage builds it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/bot_in_call.dart';
import '../providers/call_privacy.dart';
import '../providers/share_watch.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_health.dart';
import 'call_participant_tiles.dart';
import 'fullscreen_video_overlay.dart';
import 'stream_watch_marks.dart';

/// One participant's tile, shared by every place the stage lays one out: their live
/// camera when it is on (local participants included, now that there is no
/// separate enlarged self-preview to show it instead), their avatar
/// otherwise, and a way to open either full screen.
Widget participantTile(
  BuildContext context,
  VoiceParticipant participant,
  VoiceController controller,
  void Function(BuildContext anchor, VoiceParticipant participant)
  onOpenProfile, {
  double width = kCallTileMinWidth,
  double? height,
  List<Widget> Function(
    BuildContext,
    VoiceParticipant,
    VoidCallback, {
    bool withStreams,
  })?
  menuItemsBuilder,
}) {
  return Consumer(
    builder: (_, ref, _) {
      final cameraHidden =
          participant.isCameraOn &&
          streamUnwatched(ref, participant.identity, screenShare: false);
      final showsCamera = participant.isCameraOn && !cameraHidden;
      return CallParticipantTile(
        participant: participant.copyWith(
          isSpeaking: ref.watch(
            participantSpeakingProvider(participant.identity),
          ),
        ),
        isBot: watchIsBot(ref, participant),
        width: width,
        height: height,
        poorConnection: ref.watch(
          poorConnectionsProvider.select(
            (s) => s.contains(participant.identity),
          ),
        ),
        connectionUnclear: ref.watch(connectionUnclearProvider),
        privacy: ref.watch(
          callPrivacyProvider.select((call) {
            final id = participant.identity;
            if (call.unheard.contains(id)) return TilePrivacy.unheard;
            return call.connecting.contains(id)
                ? TilePrivacy.connecting
                : TilePrivacy.fine;
          }),
        ),
        shareHidden: streamUnwatched(
          ref,
          participant.identity,
          screenShare: true,
        ),
        cameraHidden: cameraHidden,
        marks: participant.presence == CallPresence.connecting
            ? const []
            : streamWatchMarks(ref, participant),
        // CallParticipantTile hands back its own context here - see its own doc.
        onTap: (anchor) => onOpenProfile(anchor, participant),
        cameraView: showsCamera
            ? controller.cameraViewFor(participant.identity)
            : null,
        onExpand: showsCamera
            ? () => showFullscreenVideo(
                context,
                identity: participant.identity,
                label: participant.isLocal ? 'Your camera' : participant.name,
                kind: FullscreenVideoKind.camera,
              )
            : null,
        // Nothing to turn down or watch for someone the call has not delivered yet.
        contextMenuItemsBuilder:
            menuItemsBuilder == null ||
                participant.presence == CallPresence.connecting
            ? null
            : (menuContext, close) =>
                  menuItemsBuilder(menuContext, participant, close),
      );
    },
  );
}
