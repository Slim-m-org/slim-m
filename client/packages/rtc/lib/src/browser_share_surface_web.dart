// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the browser's chooser picked, as the captured track says it.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_webrtc/dart_webrtc.dart' show MediaStreamTrackWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;

import 'screen_share.dart';

/// A tab reads as one application, since browsers leave the asking tab out of the choice; null where the browser does not say, as Firefox.
ShareSurface? browserShareSurface(MediaStream stream) {
  final track = stream.getVideoTracks().firstOrNull;
  if (track is! MediaStreamTrackWeb) return null;
  final settings = track.jsTrack.getSettings() as JSObject;
  return switch (
      settings.getProperty<JSString?>('displaySurface'.toJS)?.toDart) {
    'monitor' => ShareSurface.screen,
    'window' => ShareSurface.window,
    'browser' => ShareSurface.application,
    _ => null,
  };
}
