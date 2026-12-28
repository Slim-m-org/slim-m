// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What to tell somebody whose camera would not turn on.
///
/// Split out of `voice_controller.dart`, which `voice_state.dart`'s own doc
/// comment already records these diagnostics as having pushed past this
/// repo's 500-line hard ceiling once. A pure mapping from a refusal to a
/// sentence is the seam with least to do with the rest of that file: it
/// touches no controller state, no session and no provider, so it moves
/// whole rather than leaving a stub behind.
library;

import 'dart:async';

import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// [wantOn] is only ever asking "tried to turn on": a camera failing to turn
/// *off* was plainly already open, so [CameraFailureReason] has nothing
/// useful to say there. A raw cause is logged, never shown.
String cameraFailureMessage(bool wantOn, Object? cause) {
  final reason = wantOn && cause is CameraFailure ? cause.reason : null;
  final raw = cause is CameraFailure ? cause.cause : cause;
  return switch (reason) {
    CameraFailureReason.noCameraDetected =>
      'No camera detected. Check that one is connected.',
    CameraFailureReason.permissionDenied =>
      'Camera access was denied. Check your camera permission for this app.',
    CameraFailureReason.cameraUnavailable =>
      'The camera could not be opened. It may be in use by another app.',
    CameraFailureReason.chosenCameraUnavailable =>
      'Your chosen camera is not available. Choose another one.',
    CameraFailureReason.unknown || null =>
      'Could not turn the camera ${wantOn ? 'on' : 'off'}. ${readableFailure(raw) ?? ''}'
          .trim(),
  };
}

/// How long a camera toggle may stay pending before it is reported as failed.
const cameraToggleTimeout = Duration(seconds: 20);

/// The cause reported when the platform never answered a camera toggle.
class CameraToggleTimedOut implements Exception, ReadableFailure {
  const CameraToggleTimedOut();

  @override
  String toString() => 'The camera did not respond in time.';
}

/// Asks [session] for the camera, giving up after [timeout] so a camera that
/// never opens (a stalled driver, an unanswered permission prompt) cannot
/// leave the toggle pending forever. Returns whether it worked and, if not,
/// why.
Future<(bool, Object?)> setCameraWithin(
  VoiceSession session,
  bool want, {
  Duration timeout = cameraToggleTimeout,
}) async {
  try {
    final got = await session.setCameraEnabled(want).timeout(timeout);
    return (got, got ? null : session.lastError);
  } on TimeoutException catch (error, stack) {
    AppLog.swallowed(
      LogTag.voice,
      'Could not read why the camera failed',
      error,
      stack,
    );
    return (false, const CameraToggleTimedOut());
  }
}
