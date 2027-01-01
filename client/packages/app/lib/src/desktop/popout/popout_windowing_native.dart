// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The factory that picks each platform's pop-out.
///
/// Everything else in the app sees [PopOutWindowHandle], so a breaking change
/// in the framework's `_window.dart` lands in `popout_windowing_linux.dart`
/// and `popout_windowing_win32.dart`. The API only works when the build injects
/// the `windowing` feature flag; see `linux/flutter/CMakeLists.txt`,
/// `windows/flutter/CMakeLists.txt` and docs/decisions/0040.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/src/foundation/_features.dart' show isWindowingEnabled;
import 'package:slimm_platform/platform.dart' show isLinuxHost, isWindowsHost;

import 'popout_windowing.dart' show PopOutWindowFactory, PopOutWindowHandle;
import 'popout_windowing_linux.dart';
import 'popout_windowing_win32.dart';

export 'popout_windowing_win32.dart' show claimNativeMainWindow;

/// Null wherever a pop-out cannot be offered: web, macOS, and any build made
/// without the windowing flag. The arguments stand in for the host in tests.
PopOutWindowFactory? nativePopOutWindowFactory({
  bool? windowing,
  bool? linux,
  bool? windows,
}) {
  if (kIsWeb || !(windowing ?? isWindowingEnabled)) return null;
  if (linux ?? isLinuxHost) return openLinuxPopOutWindow;
  if (windows ?? isWindowsHost) return openWin32PopOutWindow;
  return null;
}
