// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The in-call surface: a header with its notice slot, what the room is
/// watching, and one stage that fits every share, camera and audio-only person
/// into the room that is left.
///
/// The fit lives in `../layout/stage_fit.dart` and is placed by
/// [CallStageFitView]; see decision 0114. A share's pin lives in
/// `shareWatchProvider`: pinned, else the newest share is the largest tile.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../modules/providers/call_scene_choice.dart';
import '../../modules/providers/module_rooms.dart';
import '../../modules/widgets/call_scene_stage.dart';
import '../providers/direct_play_provider.dart';
import '../providers/call_mini_player.dart';
import '../providers/popout_window.dart';
import '../providers/share_watch.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/call_roster_gap.dart';
import 'call_audio_banner.dart';
import 'call_captions_strip.dart';
import 'call_stage_fit_view.dart';
import 'call_stage_notice.dart';
import 'direct_play_stage.dart';
import 'watch_session_bar.dart';
import 'youtube_watch_stage.dart';

export 'participant_tile_builder.dart' show participantTile;

/// The dock's own visible height plus its margin, so the last row of
/// content reserves room rather than have the floating card cover it.
const double _dockClearance = 76;

/// The clearance a caller that does not measure its dock gets.
const double defaultDockClearance = _dockClearance;

/// The stage's own box, for a test to measure.
const callStageKey = Key('call-stage');

/// The whole in-call body: a compact header, then the fitted stage.
class CallStageLayout extends ConsumerWidget {
  const CallStageLayout({
    super.key,
    required this.controller,
    required this.onOpenProfile,
    required this.isDm,
    this.menuItemsBuilder,
    this.dockClearance = _dockClearance,
  });

  /// How much of the bottom edge the call's dock covers, measured by the
  /// caller where the dock's height varies (a phone with bot controls).
  final double dockClearance;

  final VoiceController controller;

  /// [BuildContext] is the tapped tile's own - the anchor a popover opened
  /// from it has to hang off, not the screen's outer context every tile
  /// shares. Passing the wrong one pins the popover wherever that outer
  /// context happens to render instead of beside the tile that was tapped.
  final void Function(BuildContext anchor, VoiceParticipant participant)
  onOpenProfile;

  /// A DM has no member list, so the alone hint is withheld.
  final bool isDm;

  /// A tile's own right-click/long-press quick-actions rows, bound to the
  /// participant [participantTile] builds each tile for -
  /// `participant_call_menu.dart`'s own `participantCallMenuItems`, shared
  /// with the canvas bubble's own context menu.
  final List<Widget> Function(
    BuildContext context,
    VoiceParticipant participant,
    VoidCallback close, {
    bool withStreams,
  })?
  menuItemsBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voice = ref.watch(voiceFlagsProvider);
    // The roster without speaking flags: a talker flipping must not rebuild the stage, only their tile's ring.
    final participants = ref.watch(voiceSilentRosterProvider);
    final gap = ref.watch(callRosterGapProvider);
    final watch = ref.watch(shareWatchProvider);
    final watching = ref.read(shareWatchProvider.notifier);
    final poppedOut = {
      for (final f in ref.watch(popOutLiveFeedsProvider))
        if (f.kind == FeedKind.screenShare) f.identity,
    };
    final shares = [
      for (final s in activeShares(
        participants,
        stopped: watch.stopped,
        focusedIdentity: watch.focused,
      ))
        if (!poppedOut.contains(s.identity)) s,
    ];
    final poppedOutSharers = [
      for (final p in participants)
        if (p.isScreenSharing && poppedOut.contains(p.identity)) p,
    ];
    final cameras = ref.watch(cameraWatchProvider);
    final unwatchedShares = {
      for (final p in participants)
        if (p.isScreenSharing && watch.unwatched(p.identity)) p.identity,
    };
    final hiddenCameras = {
      for (final p in participants)
        if (p.isCameraOn && cameras.unwatched(p.identity)) p.identity,
    };
    final channelId = voice.channelId;
    final partyOnCall =
        !isDm &&
        channelId != null &&
        botIsOnCall(ref, [for (final p in participants) p.identity]);
    final directStage = !partyOnCall
        ? null
        : watchingYoutube(ref, channelId)
        ? YoutubeWatchStage(channelId: channelId)
        : ref.watch(directPlayProvider(channelId).select((d) => d.active))
        ? DirectPlayStage(channelId: channelId)
        : null;
    final callScene = isDm || channelId == null
        ? null
        : _callSceneTile(ref, channelId);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.s16,
        AppSpacing.s4,
        AppSpacing.s16,
        AppSpacing.s16 + dockClearance,
      ),
      child: CallStageNotice(
        channelId: voice.channelId,
        isDm: isDm,
        banners: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isDm && voice.channelId != null)
              WatchSessionGate(
                channelId: voice.channelId!,
                participantIds: [for (final p in participants) p.identity],
              ),
            if (!isDm && voice.channelId != null)
              CallAudioBanner(channelId: voice.channelId!),
          ],
        ),
        stage: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: CallStageFitView(
                key: callStageKey,
                participants: withPendingPeers(participants, gap.connecting),
                shares: shares,
                poppedOutShares: poppedOutSharers,
                unwatchedShares: unwatchedShares,
                hiddenCameras: hiddenCameras,
                focused: watch.focused,
                directStage: directStage,
                callScene: callScene,
                controller: controller,
                onOpenProfile: onOpenProfile,
                onStopWatching: watching.stop,
                onFocus: watching.focus,
                menuItemsBuilder: menuItemsBuilder,
              ),
            ),
            // Under the stage and above the dock's clearance, so captions never cover a tile or a share.
            if (!isDm && channelId != null)
              CallCaptionsStrip(channelId: channelId),
          ],
        ),
      ),
    );
  }
}

/// The module call scene this viewer has on stage, if any (decision 0133).
({Widget child, double aspect})? _callSceneTile(
  WidgetRef ref,
  String channelId,
) {
  final choice = ref.watch(callSceneChoiceProvider(channelId));
  final pick = ref.watch(
    moduleRoomsProvider(channelId).select((rooms) {
      final scene = callSceneOnStage(rooms, choice);
      if (scene == null) return null;
      final drawn = roomScene(rooms.room(scene.moduleId)?.scene);
      return (scene: scene, aspect: callSceneAspect(drawn));
    }),
  );
  if (pick == null) return null;
  return (
    child: CallSceneStage(channelId: channelId, scene: pick.scene),
    aspect: pick.aspect,
  );
}

/// [shown] with a connecting tile for each of [pending], after everyone the call delivered.
List<VoiceParticipant> withPendingPeers(
  List<VoiceParticipant> shown,
  List<PendingPeer> pending,
) => pending.isEmpty
    ? shown
    : [
        ...shown,
        for (final p in pending)
          VoiceParticipant(
            identity: p.id,
            name: p.name,
            isSpeaking: false,
            isMuted: true,
            isLocal: false,
            isScreenSharing: false,
            presence: CallPresence.connecting,
          ),
      ];
