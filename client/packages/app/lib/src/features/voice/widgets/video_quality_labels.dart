// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words for each video quality choice, shared by Voice settings and the
/// in-call menus so the two never name one choice differently.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:slimm_rtc/rtc.dart';

String receiveVideoQualityLabel(ReceiveVideoQuality q) => switch (q) {
  ReceiveVideoQuality.max => 'Max',
  ReceiveVideoQuality.auto => 'Auto',
  ReceiveVideoQuality.balanced => 'Balanced',
  ReceiveVideoQuality.dataSaver => 'Data saver',
};

/// One sentence on what the pick changes, said under the Watching row.
String receiveVideoQualityNote(ReceiveVideoQuality q) => switch (q) {
  ReceiveVideoQuality.max =>
    'Always the sharpest video, whatever the tile size.',
  ReceiveVideoQuality.auto =>
    'Sharpness follows tile size and your connection.',
  ReceiveVideoQuality.balanced =>
    'Cameras use a medium layer; screens stay sharp.',
  ReceiveVideoQuality.dataSaver => 'The smallest layer that still reads.',
};

String cameraQualityLabel(CameraQuality q) => switch (q) {
  CameraQuality.dataSaver => '360p',
  CameraQuality.balanced => '720p',
  CameraQuality.high => '1080p',
};

/// A bitrate cap in kbps as a person reads it: Automatic for 0, else megabits.
String videoBitrateLabel(int kbps) {
  if (kbps == 0) return 'Automatic';
  final mbps = kbps / 1000;
  return '${mbps == mbps.roundToDouble() ? mbps.round() : mbps} Mbps';
}

/// The one line shown when the space's bitrate cap holds [quality] below its own ceiling.
String? shareBitrateCapNote(ScreenShareQuality quality, int capKbps) =>
    capKbps > 0 && quality.maxBitrate > capKbps * 1000
    ? 'Your space limits video to ${videoBitrateLabel(capKbps)}.'
    : null;

/// What sharing device audio sends; Linux has no way to share one window's sound alone.
String shareAudioDescription({TargetPlatform? platform}) =>
    (platform ?? defaultTargetPlatform) == TargetPlatform.linux
    ? 'Viewers hear every app playing sound, also when you share one window.'
    : 'Includes sound playing on this device.';
