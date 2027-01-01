// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The stream rows on a participant's context menu: the same verbs the share
/// tile's own menu offers, for whoever is sharing or has a camera on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/call_mini_player.dart';
import '../providers/call_share_memory.dart';
import '../providers/own_share_preview.dart';
import '../providers/popout_window.dart';
import '../providers/share_watch.dart';
import '../providers/voice_controller.dart';
import '../../../widgets/menu_host.dart';
import '../providers/voice_flags.dart' show voiceParticipantsProvider;
import 'fullscreen_video_overlay.dart';
import 'share_stage_controls.dart';
import 'stream_quality_row.dart';

/// Rows for [identity]'s live streams in the joined call; empty when they are
/// not publishing one there, which is also every rail row of another channel.
List<Widget> participantStreamMenuItems(
  BuildContext context,
  WidgetRef ref, {
  required String identity,
  required VoidCallback close,
  bool withFullscreen = true,
  bool autofocusStreamVolume = true,
  bool volumeShownAbove = false,
}) {
  final host = menuHostContext(context);
  BuildContext alive() => context.mounted ? context : host;
  final live = ref
      .read(voiceParticipantsProvider)
      .where((p) => p.identity == identity)
      .firstOrNull;
  if (live == null) return const [];
  return [
    if (live.isScreenSharing)
      ..._screenRows(
        alive,
        ref,
        live,
        close,
        withFullscreen,
        autofocusStreamVolume,
        volumeShownAbove,
      ),
    ..._cameraRows(alive, ref, live, close, withFullscreen),
  ];
}

/// The slider for the sound of [identity]'s share; null unless we watch one that has sound.
Widget? participantStreamVolume(
  WidgetRef ref,
  String identity, {
  required bool autofocus,
}) {
  final live = ref
      .read(voiceParticipantsProvider)
      .where((p) => p.identity == identity)
      .firstOrNull;
  if (live == null || live.isLocal || !live.isScreenSharing) return null;
  if (ref.read(shareWatchProvider).unwatched(identity)) return null;
  final controller = ref.read(voiceControllerProvider.notifier);
  if (!controller.volumes.hasScreenAudio(identity)) return null;
  return streamVolumeSlider(identity, controller, autofocus: autofocus);
}

VoidCallback? _popOut(WidgetRef ref, VoiceParticipant p, FeedKind kind) {
  if (!ref.read(popOutSupportedProvider)) return null;
  // Read now: the row that owns this ref can be gone by the press.
  final feeds = ref.read(popOutFeedsProvider.notifier);
  return () => feeds.open((identity: p.identity, name: p.name, kind: kind));
}

List<Widget> _screenRows(
  BuildContext Function() at,
  WidgetRef ref,
  VoiceParticipant p,
  VoidCallback close,
  bool withFullscreen,
  bool autofocusVolume,
  bool volumeShownAbove,
) {
  final watch = ref.read(shareWatchProvider.notifier);
  if (ref.read(shareWatchProvider).unwatched(p.identity)) {
    return [
      AppMenuItem(
        label: 'Watch stream',
        leading: AppIcons.preview,
        onTap: () {
          close();
          watch.watch(p.identity);
        },
      ),
    ];
  }
  final controller = ref.read(voiceControllerProvider.notifier);
  final localSource = ref.read(localShareSourceProvider);
  // The page and the window would show the app inside itself; see [OwnSharePreview].
  final preview = p.isLocal
      ? ref.read(ownSharePreviewProvider)
      : OwnSharePreview.clear;
  final poppable =
      preview.draws &&
      !(p.isLocal && ref.read(ownShareSurfaceProvider) == ShareSurface.screen);
  return shareStageMenuItems(
    close,
    ShareStageMenu(
      sharerName: p.name,
      onPopOut: poppable ? _popOut(ref, p, FeedKind.screenShare) : null,
      streamVolume: volumeShownAbove
          ? null
          : participantStreamVolume(
              ref,
              p.identity,
              autofocus: autofocusVolume,
            ),
      volumeShownAbove: volumeShownAbove,
      quality: p.isLocal
          ? null
          : StreamQualityRow(
              sampler: controller.callStats,
              identity: p.identity,
              source: CallStatsSource.screenShare,
            ),
      onStopWatching: () => watch.stop(p.identity),
      onHidePreview: preview == OwnSharePreview.anyway
          ? ref.read(ownShareAnywayProvider.notifier).hide
          : null,
      onFullscreen: withFullscreen && preview.draws
          ? () => showFullscreenVideo(
              at(),
              identity: p.identity,
              label: p.isLocal
                  ? localShareNoun(localSource)
                  : participantShareLabel(p),
              kind: FullscreenVideoKind.screenShare,
            )
          : null,
    ),
  );
}

List<Widget> _cameraRows(
  BuildContext Function() at,
  WidgetRef ref,
  VoiceParticipant p,
  VoidCallback close,
  bool withFullscreen,
) {
  final controller = ref.read(voiceControllerProvider.notifier);
  if (!p.isCameraOn) return const [];
  final watch = ref.read(cameraWatchProvider.notifier);
  if (ref.read(cameraWatchProvider).unwatched(p.identity)) {
    return [
      AppMenuItem(
        label: 'Watch camera',
        leading: AppIcons.camera,
        onTap: () {
          close();
          watch.watch(p.identity);
        },
      ),
    ];
  }
  final popOut = _popOut(ref, p, FeedKind.camera);
  return [
    if (popOut != null)
      AppMenuItem(
        label: 'Pop out camera',
        leading: AppIcons.popOut,
        onTap: () {
          close();
          popOut();
        },
      ),
    if (!p.isLocal)
      StreamQualityRow(
        sampler: controller.callStats,
        identity: p.identity,
        source: CallStatsSource.camera,
      ),
    if (!p.isLocal)
      AppMenuItem(
        label: 'Hide camera',
        leading: AppIcons.tileHide,
        onTap: () {
          close();
          watch.stop(p.identity);
        },
      ),
    if (withFullscreen)
      AppMenuItem(
        label: 'Camera full screen',
        leading: AppIcons.expand,
        onTap: () {
          close();
          showFullscreenVideo(
            at(),
            identity: p.identity,
            label: p.isLocal ? 'Your camera' : p.name,
            kind: FullscreenVideoKind.camera,
          );
        },
      ),
  ];
}
