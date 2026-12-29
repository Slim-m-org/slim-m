// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Publishing a screen share with explicit publish options.
///
/// `LocalParticipant.setScreenShareEnabled` always publishes with the room's
/// defaults, which are fixed at connect time, so a per-share quality needs the
/// track created and published here instead.
library;

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'screen_share.dart';
import 'screen_share_audio_options.dart';
import 'screen_share_codec_fallback.dart';
import 'screen_share_cursor.dart';
import 'screen_share_source_size.dart';
import 'video_codec_policy.dart';
import 'video_codec_selector.dart';
import 'video_publish_options.dart';
// ignore: implementation_imports
import 'package:livekit_client/src/managers/broadcast_manager.dart'
    as lk_broadcast;

/// Starts or stops the share on [participant]. [publishOptions] is only used
/// when a new track is published. [endSilentShare] stops a share whose encoder
/// turns out to send nothing. [chosen] waits for the system's chooser, whose
/// answer wins over [surface], so nobody is sent a share with nothing in it.
Future<void> publishScreenShare(
  lk.LocalParticipant? participant, {
  required bool enabled,
  required lk.ScreenShareCaptureOptions? options,
  required bool includeAudio,
  bool Function()? soundOff,
  required ScreenShareQuality quality,
  int? maxHeight,
  ShareSurface surface = ShareSurface.screen,
  Future<ShareSurface?> Function()? chosen,
  VideoCodecSelector? codec,
  Future<void> Function()? endSilentShare,
  bool Function()? sourceSilent,
  Future<({int width, int height})?> Function(rtc.MediaStream stream)?
      measureSource,
}) async {
  if (participant == null) return;
  if (enabled) applyShareCursor();
  if (!_publishesDirectly(participant, enabled)) {
    await participant.setScreenShareEnabled(
      enabled,
      captureScreenAudio: includeAudio,
      screenShareCaptureOptions: options,
    );
    return;
  }
  final captureOptions = options ?? const lk.ScreenShareCaptureOptions();
  final tracks = includeAudio
      ? await lk.LocalVideoTrack.createScreenShareTracksWithAudio(
          captureOptions,
        )
      : [await lk.LocalVideoTrack.createScreenShareTrack(captureOptions)];
  try {
    final shared = await chosen?.call() ?? surface;
    for (final track in tracks) {
      if (track is lk.LocalVideoTrack) {
        final fitted = await _fitToSource(
          track,
          quality,
          maxHeight,
          measureSource ?? measureCapturedSize,
        );
        final decision = codec?.decide(
          VideoSource.screenShare,
          fitted.maxBitrate,
        );
        try {
          await participant.publishVideoTrack(
            track,
            publishOptions: screenSharePublishOptionsFor(
              fitted,
              codec: decision,
              surface: shared,
            ),
          );
        } on Object catch (e) {
          logCodecPublishFailed(VideoSource.screenShare, decision, e);
          rethrow;
        }
        if (codec != null && decision != null && endSilentShare != null) {
          watchShareEncoder(
            participant,
            codec,
            decision,
            endShare: endSilentShare,
            sourceSilent: sourceSilent,
          );
        }
      } else if (track is lk.LocalAudioTrack) {
        await publishScreenShareAudio(
          participant,
          track,
          muted: soundOff?.call() ?? false,
        );
      }
    }
  } catch (_) {
    for (final track in tracks) {
      await track.stop();
    }
    rethrow;
  }
}

/// Corrects [track]'s options so LiveKit lays out its layers for the size actually captured.
Future<ScreenShareQuality> _fitToSource(
  lk.LocalVideoTrack track,
  ScreenShareQuality quality,
  int? maxHeight,
  Future<({int width, int height})?> Function(rtc.MediaStream) measure,
) async {
  final clock = Stopwatch()..start();
  final size = await measure(track.mediaStream);
  AppLog.info(
    LogTag.voice,
    size == null
        ? 'Screen share size not read after ${clock.elapsedMilliseconds} ms; '
            'fitting the chosen ${quality.id}'
        : 'Screen share size ${size.width}x${size.height} read in '
            '${clock.elapsedMilliseconds} ms',
  );
  final fit = fitMeasured(quality, size, maxHeight: maxHeight);
  final dimensions = track.currentOptions.params.dimensions;
  if (fit.quality == quality &&
      fit.width == dimensions.width &&
      fit.height == dimensions.height) {
    return quality;
  }
  track.currentOptions =
      (track.currentOptions as lk.ScreenShareCaptureOptions).copyWith(
    params: lk.VideoParameters(
      dimensions: lk.VideoDimensions(fit.width, fit.height),
      encoding: lk.VideoEncoding(
        maxBitrate: fit.quality.maxBitrate,
        maxFramerate: fit.quality.fps,
      ),
    ),
  );
  return fit.quality;
}

// Stopping, unmuting an existing share, and iOS before its broadcast starts stay on LiveKit's own path.
bool _publishesDirectly(lk.LocalParticipant participant, bool enabled) {
  if (!enabled) return false;
  final existing = participant.getTrackPublicationBySource(
    lk.TrackSource.screenShareVideo,
  );
  if (existing != null) return false;
  final onIOS = lk.lkPlatformIs(lk.PlatformType.iOS);
  return !onIOS || lk_broadcast.BroadcastManager().isBroadcasting;
}
