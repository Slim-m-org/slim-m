// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reads the session variables libwebrtc picks its capturer by.
library;

import 'dart:io';

/// The same rule as the plugin's `CapturesThroughPortal`: Wayland uses the portal's
/// chooser, X11 lists screens and windows for the app's own.
bool sharesThroughPortal([Map<String, String>? environment]) {
  final env = environment ?? Platform.environment;
  if (env['WAYLAND_DISPLAY']?.isEmpty ?? true) return false;
  return (env['XDG_SESSION_TYPE'] ?? '').startsWith('wayland') ||
      (env['DISPLAY']?.isEmpty ?? true);
}
