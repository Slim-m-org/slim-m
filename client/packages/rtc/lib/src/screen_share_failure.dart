// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why a screen share did not start, from what the platform is able to say;
/// `camera_failure.dart` is the camera's own.
library;

enum ScreenShareFailureReason {
  /// Someone closed the browser's own chooser. Not a failure to report.
  cancelled,

  /// The computer's privacy settings do not let this app capture the screen.
  blockedBySystem,

  /// The picked screen or window could not be read.
  unreadable,

  unknown,
}

/// Browsers report a closed chooser and a refusal both as `NotAllowedError`;
/// Chrome alone marks the computer's own refusal, with "by system".
ScreenShareFailureReason classifyScreenShareFailure(Object? error) {
  final text = '$error';
  if (text.contains('NotAllowedError')) {
    return text.contains('by system')
        ? ScreenShareFailureReason.blockedBySystem
        : ScreenShareFailureReason.cancelled;
  }
  if (text.contains('NotReadableError')) {
    return ScreenShareFailureReason.unreadable;
  }
  return ScreenShareFailureReason.unknown;
}
