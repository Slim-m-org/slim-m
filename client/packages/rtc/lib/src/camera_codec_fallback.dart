// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moves a live camera from a software H.264 encoder to VP8 without undoing a
/// camera-off press made while the move was under way.
library;

/// [wanted] is the last thing asked of the camera, however often it was pressed.
Future<void> fallBackCameraToVp8({
  required bool Function() wanted,
  required bool Function() live,
  required Future<void> Function() unpublish,
  required Future<void> Function() republish,
  required Future<void> Function() turnOff,
}) async {
  if (!wanted() || !live()) return;
  await unpublish();
  if (!wanted()) return;
  await republish();
  if (!wanted()) await turnOff();
}
