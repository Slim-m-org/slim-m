// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Makes the browser's back button close a sheet before it changes the page, and leaves a full-screen ring alone.
///
/// On the web, back arrives as route information, which go_router answers by replacing the pages
/// under a sheet or drawer that has no history entry of its own. [BrowserBackGuard] closes that
/// surface instead and puts the address back, so the next back goes where this one would have.
///
/// Route information does not say whether it came from history or a typed address, so a typed one
/// with a sheet open is treated as back too.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'browser_forward_step.dart';
import 'features/voice/providers/ring_cover.dart';
import 'providers/overlay_cover.dart';
import 'routing/router.dart';

/// Where the shell's drawers say how to close; a plain field, so setting it never notifies mid-build.
class DrawerBackHandle {
  /// Set while a shell scaffold is mounted; returns whether it closed a drawer.
  bool Function()? close;
}

final drawerBackProvider = Provider<DrawerBackHandle>(
  (ref) => DrawerBackHandle(),
);

/// It has to be registered before the router's own observer, as [CallbackRouteGuard] is.
class BrowserBackGuard with WidgetsBindingObserver {
  BrowserBackGuard(
    this._container, {
    bool isWeb = kIsWeb,
    Future<bool> Function() stepForward = stepBrowserForward,
  }) : _isWeb = isWeb,
       _stepForward = stepForward;

  /// The account on screen, read at each press.
  final ProviderContainer Function() _container;
  final bool _isWeb;
  final Future<bool> Function() _stepForward;

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    if (!_isWeb) return false;
    final container = _container();
    if (routeInformation.uri == _shown(container).uri) return true;
    if (container.read(ringCoverProvider).covering) {
      await _restoreAddress(container);
      return true;
    }
    final sheet = container.read(overlayCoverProvider).topPageless;
    final closeDrawer = container.read(drawerBackProvider).close;
    if (sheet == null && (closeDrawer == null || !closeDrawer())) return false;
    // A sheet that asks before closing may refuse; either way the page stays.
    if (sheet != null) await sheet.navigator?.maybePop();
    await _restoreAddress(container);
    return true;
  }

  RouteInformation _shown(ProviderContainer container) =>
      container.read(routerProvider).routeInformationProvider.value;

  /// Forward, not a push: Chrome skips script-pushed entries on the next back.
  Future<void> _restoreAddress(ProviderContainer container) async {
    if (await _stepForward()) return;
    final shown = _shown(container);
    await SystemNavigator.routeInformationUpdated(
      uri: shown.uri,
      state: shown.state,
    );
  }
}
