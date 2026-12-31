// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the app's own window stands on the screen being shared.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart';

import '../../screen_overlay/providers/screen_annotation_mapping.dart';
import '../../screen_overlay/providers/screen_overlay_state.dart';
import 'voice_controller.dart';

enum SharedScreenPlace {
  /// The app is on the shared screen.
  here,

  /// The app is on another monitor.
  elsewhere,

  /// Nobody can say.
  unknown,
}

enum ShareHost { phone, desktop, browser }

final shareHostProvider = Provider<ShareHost>(
  (ref) => kIsWeb
      ? ShareHost.browser
      : isDesktopHost
      ? ShareHost.desktop
      : ShareHost.phone,
);

/// How many monitors the engine knows of; a provider so a test can say.
final displayCountProvider = Provider<int Function()>(
  (ref) =>
      () => WidgetsBinding.instance.platformDispatcher.displays.length,
);

/// Where the app on monitor [app] of [count] stands when [shared] is the shared one, null where the desktop does not say.
///
/// A shape is no answer: a region cut out of the app's own monitor may have another monitor's.
SharedScreenPlace placeOfSharedScreen(
  int count, {
  required int? app,
  required int? shared,
}) {
  if (app == null || app >= count || shared == null) {
    return SharedScreenPlace.unknown;
  }
  return shared == app ? SharedScreenPlace.here : SharedScreenPlace.elsewhere;
}

class _OnMetrics with WidgetsBindingObserver {
  _OnMetrics(this.changed);

  final void Function() changed;

  @override
  void didChangeMetrics() => changed();
}

/// Asks again every second, for no desktop reports the app's window moving to another monitor.
/// The monitors themselves are read once per layout, by the screen overlay's controller.
class SharedScreenPlaceWatch extends AutoDisposeNotifier<SharedScreenPlace> {
  static const _every = Duration(seconds: 1);

  bool _checking = false;
  bool _live = false;

  @override
  SharedScreenPlace build() {
    switch (ref.watch(shareHostProvider)) {
      case ShareHost.phone:
        return SharedScreenPlace.here;
      case ShareHost.browser:
        return SharedScreenPlace.unknown;
      case ShareHost.desktop:
    }
    final alone = _oneMonitor;
    // A window only reaches a monitor plugged in later by a move, which its metrics tell.
    final metrics = _OnMetrics(() {
      if (_oneMonitor != alone) ref.invalidateSelf();
    });
    WidgetsBinding.instance.addObserver(metrics);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(metrics));
    if (alone) return SharedScreenPlace.here;
    _live = true;
    ref.listen(screenOverlaySupportProvider, (_, _) => unawaited(_check()));
    final timer = Timer.periodic(_every, (_) => unawaited(_check()));
    ref.onDispose(() {
      _live = false;
      timer.cancel();
    });
    scheduleMicrotask(() => unawaited(_check()));
    return SharedScreenPlace.unknown;
  }

  bool get _oneMonitor => ref.read(displayCountProvider)() == 1;

  Future<void> _check() async {
    if (_checking || !_live) return;
    _checking = true;
    var place = SharedScreenPlace.unknown;
    try {
      place = _oneMonitor
          ? SharedScreenPlace.here
          : await _ask().timeout(const Duration(seconds: 2));
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not tell which monitor the app is on',
        error,
        stack,
      );
    } finally {
      _checking = false;
    }
    if (_live) state = place;
  }

  Future<SharedScreenPlace> _ask() async {
    final windows = ref.read(overlayHostIsWindowsProvider);
    final portal = ref.read(portalScreenProvider);
    final overlay = ref.read(screenOverlayProvider);
    final share = ref.read(voiceControllerProvider.notifier).share;
    final support = await ref.read(screenOverlaySupportProvider.future);
    final monitors = support.monitors;
    if (monitors.isEmpty) return SharedScreenPlace.unknown;
    final app = await overlay.appMonitor();
    final picked = pickSharedMonitors(
      monitors,
      portalIndex: windows ? null : await portal.find(monitors),
      sourceId: windows ? share.lastShareSourceId : null,
      screenNumber: windows
          ? screenNumberFromLabel(share.lastShareSource?.name ?? '')
          : null,
    );
    return placeOfSharedScreen(
      monitors.length,
      app: app,
      shared: picked.length == 1 ? picked.single : null,
    );
  }
}

final sharedScreenPlaceProvider =
    AutoDisposeNotifierProvider<SharedScreenPlaceWatch, SharedScreenPlace>(
      SharedScreenPlaceWatch.new,
    );
