// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `cameraFailureMessage` turns a camera toggle failure into what the user
/// reads. Two rules were untested: a reason-specific message is shown only when
/// turning the camera *on* (a failure to turn it off is never "permission
/// denied", which is about access, not release), and the fallback names the
/// direction that failed and trims a missing cause rather than leaving a
/// dangling space.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_camera_failure.dart';
import 'package:slimm_rtc/rtc.dart';

void main() {
  test('turning on surfaces the specific reason', () {
    expect(
      cameraFailureMessage(
        true,
        const CameraFailure('boom', CameraFailureReason.permissionDenied),
      ),
      contains('denied'),
    );
    expect(
      cameraFailureMessage(
        true,
        const CameraFailure('boom', CameraFailureReason.noCameraDetected),
      ),
      contains('No camera detected'),
    );
  });

  test('a vanished chosen camera says so and points at the picker', () {
    expect(
      cameraFailureMessage(
        true,
        const CameraFailure(
          ChosenCameraUnavailable(),
          CameraFailureReason.chosenCameraUnavailable,
        ),
      ),
      contains('chosen camera is not available'),
    );
  });

  test('turning off never shows a reason, only the generic off message', () {
    final message = cameraFailureMessage(
      false,
      const CameraFailure('boom', CameraFailureReason.permissionDenied),
    );
    expect(message, contains('off'));
    expect(message, isNot(contains('denied')));
  });

  test('a cause without words of its own is left to the log', () {
    for (final cause in [
      'raw error',
      const CameraFailure('boom', CameraFailureReason.unknown),
    ]) {
      expect(
        cameraFailureMessage(true, cause),
        'Could not turn the camera on.',
      );
    }
    expect(
      cameraFailureMessage(true, const CameraToggleTimedOut()),
      endsWith('The camera did not respond in time.'),
    );
  });

  test('a null cause is trimmed, leaving no dangling space', () {
    expect(cameraFailureMessage(true, null), 'Could not turn the camera on.');
  });
}
