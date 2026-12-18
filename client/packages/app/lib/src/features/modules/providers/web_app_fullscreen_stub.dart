// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:window_manager/window_manager.dart';

bool get _hasWindow =>
    defaultTargetPlatform == TargetPlatform.linux ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.macOS;

/// Whether the window is full screen now; false where there is no window.
Future<bool> webAppIsFullscreen() async =>
    _hasWindow && await windowManager.isFullScreen();

/// Nothing to follow: in a window only the app's own button changes it.
Stream<bool> webAppFullscreenChanges() => const Stream.empty();

/// Puts the window into or out of full screen.
Future<void> setWebAppFullscreen(bool on) async {
  if (_hasWindow) await windowManager.setFullScreen(on);
}
