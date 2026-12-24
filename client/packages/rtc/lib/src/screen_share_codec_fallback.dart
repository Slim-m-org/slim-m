// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a running screen share does when its H.264 encoder is software or silent.
///
/// The share cannot move to VP8 while it runs: LiveKit stops the capture with the
/// publication, so only a share started afterwards has a picture on VP8.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag, ignoreError;

import 'video_codec_policy.dart';
import 'video_codec_selector.dart';

/// Puts the next start on VP8, and calls [endShare] when this share sends [noFrames].
///
/// A software encoder still sends a picture, so that share runs on.
Future<void> actOnShareEncoderVerdict(
  VideoCodecSelector codec,
  String reason, {
  required bool noFrames,
  required Future<void> Function() endShare,
}) async {
  AppLog.info(
    LogTag.voice,
    'Screen share ${noFrames ? 'sends nothing' : 'keeps h264'}, '
    'the next one uses vp8: $reason',
  );
  codec.forceSoftware();
  if (noFrames) await endShare();
}

/// Watches a fresh H.264 share; [endShare] stops it when the encoder sends nothing.
void watchShareEncoder(
  lk.LocalParticipant participant,
  VideoCodecSelector codec,
  VideoCodecDecision decision, {
  required Future<void> Function() endShare,
  bool Function()? sourceSilent,
}) {
  var noFrames = false;
  unawaited(
    checkEncoderFallback(
      source: VideoSource.screenShare,
      track: () => participant
          .getTrackPublicationBySource(lk.TrackSource.screenShareVideo)
          ?.track as lk.LocalVideoTrack?,
      decision: decision,
      sourceSilent: sourceSilent,
      interval: codec.encoderCheckInterval,
      onNoFrames: (encoder) {
        noFrames = true;
        codec.reportNoFrames(encoder);
      },
      onFallback: (reason) => actOnShareEncoderVerdict(
        codec,
        reason,
        noFrames: noFrames,
        endShare: endShare,
      ),
    ).catchError(
      ignoreError(LogTag.voice, 'check the encoder of the screen share'),
    ),
  );
}
