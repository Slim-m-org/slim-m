// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two things a caller has to say and be told about a screen share: how
/// it may be published, and what asking actually did.
///
/// Split out of `voice_session.dart` because neither depends on a session or
/// on LiveKit, and both are read by the UI far from any call.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// The capture resolution of a screen share.
enum ScreenShareResolution {
  p720(width: 1280, height: 720),
  p1080(width: 1920, height: 1080),
  p1440(width: 2560, height: 1440),
  p2160(width: 3840, height: 2160);

  const ScreenShareResolution({required this.width, required this.height});

  final int width;
  final int height;

  String get label => '${height}p';
}

/// The capture frame rate of a screen share.
enum ScreenShareFps {
  fps15(15, '15 fps'),
  fps30(30, '30 fps'),
  fps60(60, '60 fps'),
  fps120(120, '120 fps');

  const ScreenShareFps(this.value, this.label);

  final int value;
  final String label;
}

/// How a screen share is published: a resolution and a frame rate, with the
/// bitrate ceiling derived from the pair (see docs/video-quality.md).
///
/// Ceilings rather than preferences: an unbounded share on a 4K monitor will
/// happily saturate a home upload and starve the audio it is supposed to
/// accompany, and audio degrading is far more noticeable than a slightly softer
/// screen.
class ScreenShareQuality {
  const ScreenShareQuality(this.resolution, this.frameRate);

  /// What a share published before the two choices were separate.
  static const standard = ScreenShareQuality(
    ScreenShareResolution.p1080,
    ScreenShareFps.fps30,
  );

  /// Every pair, resolution-major.
  static final all = [
    for (final r in ScreenShareResolution.values)
      for (final f in ScreenShareFps.values) ScreenShareQuality(r, f),
  ];

  /// Bits per second by [resolution.index][frameRate.index].
  ///
  /// Each cell is about where more bits stop being visible for game and video
  /// content; see docs/video-quality.md. They are ceilings: congestion control
  /// still sends less on a slower upload.
  @visibleForTesting
  static const bitrateTable = [
    [2500000, 5000000, 7500000, 11000000],
    [4000000, 8000000, 12000000, 18000000],
    [8000000, 16000000, 24000000, 36000000],
    [15000000, 35000000, 50000000, 50000000],
  ];

  /// The most any tier may publish.
  static const bitrateCeiling = 50000000;

  final ScreenShareResolution resolution;
  final ScreenShareFps frameRate;

  int get width => resolution.width;
  int get height => resolution.height;
  int get fps => frameRate.value;
  int get maxBitrate => bitrateTable[resolution.index][frameRate.index];

  /// The stored form, such as `1080p30`.
  String get id => '${resolution.height}p${frameRate.value}';

  /// The pair [id] names, or null when it names none.
  static ScreenShareQuality? fromId(String? id) {
    for (final q in all) {
      if (q.id == id) return q;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenShareQuality &&
      other.resolution == resolution &&
      other.frameRate == frameRate;

  @override
  int get hashCode => Object.hash(resolution, frameRate);

  @override
  String toString() => 'ScreenShareQuality($id)';
}

/// What a share is really published at once the captured source is known.
class ScreenShareFit {
  const ScreenShareFit({
    required this.quality,
    required this.width,
    required this.height,
  });

  /// The tier whose bitrate and frame rate apply to [width] by [height].
  final ScreenShareQuality quality;
  final int width;
  final int height;
}

/// Never publishes above the shared source or the space ceiling.
///
/// A 1080p screen with the 2160p tier picked would otherwise hand the encoder
/// a 3840x2160 layout and a 12 Mbps top layer it can never fill.
///
/// The source is the size capture delivered, which the platform has already
/// scaled down to fit the tier's box. A source as wide as the tier is
/// therefore as big as the tier, however short: an ultrawide scaled to
/// 1920x804 keeps the 1080p tier instead of falling to 720p.
ScreenShareFit fitScreenShare(
  ScreenShareQuality chosen, {
  required int sourceWidth,
  required int sourceHeight,
  int? maxHeight,
}) {
  final capped = [chosen.height, if (maxHeight != null) maxHeight].reduce(
    (a, b) => a < b ? a : b,
  );
  final cappedTier = _tierWithin(capped);
  final shorter = sourceHeight < capped ? sourceHeight : capped;
  final limit = sourceWidth >= cappedTier.width ? capped : shorter;
  final quality = ScreenShareQuality(_tierWithin(limit), chosen.frameRate);
  return ScreenShareFit(
    quality: quality,
    width: quality.width < sourceWidth ? quality.width : sourceWidth,
    height: quality.height < sourceHeight ? quality.height : sourceHeight,
  );
}

ScreenShareResolution _tierWithin(int height) =>
    ScreenShareResolution.values.lastWhere(
      (r) => r.height <= height,
      orElse: () => ScreenShareResolution.values.first,
    );

/// [fitScreenShare] for a measured [size], or for the chosen tier itself when no first frame arrived.
///
/// The space ceiling still has to hold when the measurement times out, or a late Wayland frame would let a share past it.
ScreenShareFit fitMeasured(
  ScreenShareQuality chosen,
  ({int width, int height})? size, {
  int? maxHeight,
}) =>
    fitScreenShare(
      chosen,
      sourceWidth: size?.width ?? chosen.width,
      sourceHeight: size?.height ?? chosen.height,
      maxHeight: maxHeight,
    );

/// A screen the OS will let this app capture; on Windows and macOS also a window.
/// Linux lists screens only: enumerating windows through libwebrtc's capturer segfaults on Fedora Wayland (exit 139), which Dart cannot catch, and the portal picker chooses there.
class ScreenShareSource {
  const ScreenShareSource({
    required this.id,
    required this.name,
    this.isWindow = false,
    this.isApplication = false,
    this.isOwnWindow = false,
  });

  /// Opaque to us, and the only thing `getDisplayMedia` matches on.
  final String id;

  /// The capturer's own label, 'Screen 1' and up on Linux.
  final String name;

  /// A single window rather than a whole screen.
  final bool isWindow;

  /// Every window of one program, and only that program's audio.
  final bool isApplication;

  /// The app's own main window, which cannot be captured safely once it is hidden.
  final bool isOwnWindow;

  /// A whole screen, neither one window nor one program.
  bool get isScreen => !isWindow && !isApplication;
}

/// What a share captures, which travels to viewers as the published track's name.
enum ShareSurface {
  screen(null, 'screen'),
  window('share-window', 'window'),
  application('share-app', 'app');

  const ShareSurface(this.trackName, this.noun);

  /// Null leaves the name to the SFU, which is what every older build sends.
  final String? trackName;

  /// The word for it in "Ada's window".
  final String noun;

  static ShareSurface fromTrackName(String? name) => values.firstWhere(
        (s) => s.trackName != null && s.trackName == name,
        orElse: () => ShareSurface.screen,
      );
}

/// What asking to share a screen actually did.
///
/// Deliberately not a bool. On iOS "the request went through" and "somebody
/// can see a screen" are two different moments with a user in between: capture
/// runs in a broadcast upload extension that only the system picker can start.
/// A bool has to pick one of those to mean, and either choice makes the button
/// lie in one direction. See [BroadcastBridge] for why the platform is like
/// this.
enum ScreenShareOutcome {
  /// A screen track is published. Everyone in the call can see it now.
  started,

  /// The request went through, nothing is published yet, and it is up to the
  /// user: iOS has been asked to show its broadcast picker. If they dismiss
  /// it, nothing further happens and no failure is reported anywhere.
  pendingBroadcast,

  /// This build cannot share a screen at all, because it has no working
  /// broadcast extension. Asking again will not help.
  unsupported,

  /// Sharing is off, as asked.
  stopped,

  /// The request failed outright. [VoiceSession.lastError] says how.
  failed,
}
