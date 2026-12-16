// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which screen shares and cameras the viewer watches, and which share has their focus.
///
/// Both are keyed by person. A hide is remembered and beats the "watch automatically"
/// switches; a watch lasts for the rest of the call (see [StreamWatchController]).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart';
import '../../messages/providers/attachment_preview_bytes.dart'
    show attachmentPreviewScope;
import 'share_choices.dart';
import 'stream_watch_controller.dart';
import 'voice_controller.dart';
import 'voice_flags.dart';
import 'voice_settings_controller.dart';

export 'stream_watch_controller.dart';

/// Every watched sharer: the focused one first, then remote in roster order, then local.
List<VoiceParticipant> activeShares(
  List<VoiceParticipant> participants, {
  Set<String> stopped = const {},
  String? focusedIdentity,
}) {
  final remote = <VoiceParticipant>[];
  final local = <VoiceParticipant>[];
  for (final p in participants) {
    if (!p.isScreenSharing || stopped.contains(p.identity)) continue;
    (p.isLocal ? local : remote).add(p);
  }
  final all = [...remote, ...local];
  final focusAt = all.indexWhere((p) => p.identity == focusedIdentity);
  if (focusAt > 0) all.insert(0, all.removeAt(focusAt));
  return all;
}

/// Whose [kind] of stream the viewer sees as a box to click rather than video.
///
/// [screenShare] picks screen shares over cameras; the viewer's own preview is never in it unless they hid it.
bool streamUnwatched(
  WidgetRef ref,
  String identity, {
  required bool screenShare,
}) => ref.watch(
  (screenShare ? shareWatchProvider : cameraWatchProvider).select(
    (w) => w.unwatched(identity),
  ),
);

/// Starts [identity]'s stream, which opening it in a pop-out or full screen means.
void watchStream(WidgetRef ref, String identity, {required bool screenShare}) =>
    ref
        .read((screenShare ? shareWatchProvider : cameraWatchProvider).notifier)
        .watch(identity);

StateNotifierProvider<StreamWatchController, ShareWatchState> _watchProvider({
  required bool screenShare,
}) => StateNotifierProvider<StreamWatchController, ShareWatchState>((ref) {
  final controller = StreamWatchController(
    (keys) {
      final blocking = ref.read(voiceControllerProvider.notifier).blocking;
      screenShare
          ? blocking.setShareBlocked(keys)
          : blocking.setCameraBlocked(keys);
    },
    screenShare: screenShare,
    store: screenShare
        ? PrefsHiddenSharesStore(
            () => ref.read(preferencesProvider).valueOrNull,
            attachmentPreviewScope(ref.watch(serverUrlProvider)),
          )
        : PrefsHiddenCamerasStore(
            () => ref.read(preferencesProvider).valueOrNull,
          ),
    autoWatch: () => ref.read(
      voiceSettingsControllerProvider.select(
        (s) => screenShare ? s.autoWatchShares : s.autoWatchCameras,
      ),
    ),
  );
  // The cameras' controller has listeners of its own, so it must exist whenever this one does.
  if (screenShare) ref.read(cameraWatchProvider);
  ref.listen<bool>(
    voiceSettingsControllerProvider.select(
      (s) => screenShare ? s.autoWatchShares : s.autoWatchCameras,
    ),
    (was, now) {
      if (now && !was!) controller.autoWatchTurnedOn();
    },
  );
  Set<String> streaming(List<VoiceParticipant> people) => {
    for (final p in people)
      if (screenShare ? p.isScreenSharing : p.isCameraOn) p.identity,
  };
  Set<String> self(List<VoiceParticipant> people) => {
    for (final p in people)
      if (p.isLocal) p.identity,
  };
  // At once: a stream that starts mid-join or in a hidden window must be blocked before it is heard.
  ref.listen<List<VoiceParticipant>>(
    voiceParticipantsAtOnce,
    (_, people) => controller.offer(streaming(people), self: self(people)),
    fireImmediately: true,
  );
  // A dropped call reports an empty roster, then its state; a frame shows both together, so the choices wait for the rejoin.
  ref.listen<List<VoiceParticipant>>(voiceParticipantsProvider, (_, people) {
    if (ref.read(voiceFlagsProvider).state != VoiceSessionState.connected) {
      return;
    }
    controller.prune(streaming(people), self: self(people));
  }, fireImmediately: true);
  // At once: a call that ends in a hidden window must not hand its choices to the next one.
  ref.listen<String?>(
    voiceChannelAtOnce,
    (_, next) => controller.clear(switching: next != null),
  );
  return controller;
});

/// The screen shares the viewer is not watching, and the focused one.
final shareWatchProvider = _watchProvider(screenShare: true);

/// The cameras the viewer is not watching.
final cameraWatchProvider = _watchProvider(screenShare: false);
