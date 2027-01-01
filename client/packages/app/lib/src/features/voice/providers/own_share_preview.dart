// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the app may draw the preview of our own share.
///
/// A preview of the screen it stands on shows itself inside itself, once more
/// with every frame, and everybody who watches the share sees just that.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart' show Size, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart'
    show
        ScreenShareSource,
        ShareSurface,
        localShareCapturedSize,
        localShareSurface,
        ownMainWindowTitle;

import '../../../providers/session_scope.dart';
import 'call_share_memory.dart';
import 'shared_screen_place.dart';
import 'voice_controller.dart';
import 'voice_flags.dart';

enum OwnSharePreview {
  /// It cannot show the app inside itself.
  clear,

  /// It may, and the person asked for it anyway.
  anyway,

  /// Nobody can tell, so it stays away until it is asked for.
  mayMirror,

  /// It would.
  mirrors;

  bool get draws => this == clear || this == anyway;
}

/// The size of the app's main window in pixels; a provider so a test can say.
final mainWindowSizeProvider = Provider<Size? Function()>(
  (ref) =>
      () =>
          WidgetsBinding.instance.platformDispatcher.implicitView?.physicalSize,
);

final _pickedSurface = Provider.autoDispose<ShareSurface?>(
  (ref) => _follow(ref, localShareSurface),
);

T _follow<T>(Ref ref, ValueListenable<T> source) {
  source.addListener(ref.invalidateSelf);
  ref.onDispose(() => source.removeListener(ref.invalidateSelf));
  return source.value;
}

/// The running share: another call or a new share starts everything here over.
final _runningShare = voiceFlagsProvider.select(
  (v) => (v.channelId, v.screenSharing),
);

/// The person asked to see the preview though it may mirror; forgotten with the share.
class OwnShareAnyway extends Notifier<bool> {
  @override
  bool build() {
    followSession(ref);
    ref.watch(_runningShare);
    return false;
  }

  void show() => state = true;

  void hide() => state = false;
}

final ownShareAnywayProvider = NotifierProvider<OwnShareAnyway, bool>(
  OwnShareAnyway.new,
);

/// Whether the window picked in the portal's chooser has our own window's shape, the one thing the portal lets us compare.
///
/// Judged once per share, on its first picture: later our window goes full
/// screen and back, and takes on the shape of any full screen game.
class SharedWindowLooksOwn extends Notifier<bool> {
  @override
  bool build() {
    followSession(ref);
    ref.watch(_runningShare);
    void judge() {
      if (localShareCapturedSize.value == null) return;
      localShareCapturedSize.removeListener(judge);
      state = _looksOwn;
    }

    if (localShareCapturedSize.value != null) return _looksOwn;
    localShareCapturedSize.addListener(judge);
    ref.onDispose(() => localShareCapturedSize.removeListener(judge));
    return true;
  }

  bool get _looksOwn {
    final shared = localShareCapturedSize.value;
    final own = ref.read(mainWindowSizeProvider)();
    if (shared == null || own == null || own.isEmpty || shared.height == 0) {
      return true;
    }
    final aspect = shared.width / shared.height;
    return (aspect - own.aspectRatio).abs() <= aspect * 0.03;
  }
}

final sharedWindowLooksOwnProvider =
    NotifierProvider<SharedWindowLooksOwn, bool>(SharedWindowLooksOwn.new);

/// What our own running share captures, or null while we share nothing.
final ownShareSurfaceProvider = Provider.autoDispose<ShareSurface?>((ref) {
  final published = ref.watch(
    voiceParticipantsProvider.select(
      (people) => people
          .where((p) => p.isLocal && p.isScreenSharing)
          .firstOrNull
          ?.shareSurface,
    ),
  );
  // A browser's choice is not in the published name.
  return published == ShareSurface.screen
      ? ref.watch(_pickedSurface) ?? published
      : published;
});

final ownSharePreviewProvider = Provider.autoDispose<OwnSharePreview>((ref) {
  final picked = ref.watch(_pickedSurface);
  final preview = switch (ref.watch(ownShareSurfaceProvider)) {
    null || ShareSurface.application => OwnSharePreview.clear,
    ShareSurface.window => _ofWindow(ref, picked),
    ShareSurface.screen => _ofScreen(ref, picked),
  };
  return preview == OwnSharePreview.mayMirror &&
          ref.watch(ownShareAnywayProvider)
      ? OwnSharePreview.anyway
      : preview;
});

ScreenShareSource? _source(Ref ref) {
  final remembered = ref.watch(localShareSourceProvider);
  return ref.read(voiceControllerProvider.notifier).share.lastShareSource ??
      remembered;
}

OwnSharePreview _ofWindow(Ref ref, ShareSurface? picked) {
  if (picked == null) {
    // The app listed this window itself, so its name is known.
    final source = _source(ref);
    if (source?.isOwnWindow ?? false) return OwnSharePreview.mirrors;
    return source?.name.trim() == ownMainWindowTitle
        ? OwnSharePreview.mayMirror
        : OwnSharePreview.clear;
  }
  // A browser's window says nothing of itself, and the app is a part of one.
  final looksOwn =
      ref.watch(shareHostProvider) == ShareHost.browser ||
      ref.watch(sharedWindowLooksOwnProvider);
  return looksOwn ? OwnSharePreview.mayMirror : OwnSharePreview.clear;
}

OwnSharePreview _ofScreen(Ref ref, ShareSurface? picked) {
  final place = ref.watch(sharedScreenPlaceProvider);
  if (place == SharedScreenPlace.elsewhere) return OwnSharePreview.clear;
  if (place == SharedScreenPlace.unknown) return OwnSharePreview.mayMirror;
  // With no answer from the chooser it may be a window after all.
  final surelyScreen =
      picked == ShareSurface.screen ||
      ref.watch(shareHostProvider) == ShareHost.phone ||
      (ref
              .read(voiceControllerProvider.notifier)
              .video
              .screenShareSourcePickerUseful &&
          (_source(ref)?.isScreen ?? false));
  return surelyScreen ? OwnSharePreview.mirrors : OwnSharePreview.mayMirror;
}
