// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One participant's tile as the call stage builds it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/providers/user_profiles.dart';
import '../providers/share_watch.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_health.dart';
import 'call_participant_tiles.dart';
import 'fullscreen_video_overlay.dart';
import 'unwatched_feed.dart';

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
        // The voice that reads a /tts line carries its author's id, who may be a bot; it hears nobody.
        isBot:
            !participant.isSpeechSynth &&
            ref.watch(
              userProfileProvider(
                participant.identity,
              ).select((profile) => profile.valueOrNull?.isBot ?? false),
            ),
        width: width,
        height: height,
        poorConnection: ref.watch(
          poorConnectionsProvider.select(
            (s) => s.contains(participant.identity),
          ),
        ),
        shareHidden: streamUnwatched(
          ref,
          participant.identity,
          screenShare: true,
        ),
        hiddenCamera: cameraHidden
            ? UnwatchedFeedCard(
                identity: participant.identity,
                name: participant.name,
                screenShare: false,
                named: false,
                onWatch: () =>
                    watchStream(ref, participant.identity, screenShare: false),
              )
            : null,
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
