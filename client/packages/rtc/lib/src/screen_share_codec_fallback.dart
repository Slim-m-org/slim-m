// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moves a running screen share from a software H.264 encoder to VP8 without
/// ending the capture, which would re-prompt the Wayland portal.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'video_codec_policy.dart';
import 'video_codec_selector.dart';

/// The two steps of the move, so the order is testable without a room.
abstract interface class ShareRepublisher {
  /// Drops the publication but leaves the capture running.
  Future<void> unpublishKeepingCapture();

  /// Publishes the same capture again with VP8.
  Future<void> republishAsVp8();

  /// Ends the capture after a failed republish, so nothing keeps recording.
  Future<void> stopCapture();
}

/// Switches the share to VP8 for the rest of the session.
///
/// Returns false when the republish failed and the capture was stopped.
Future<bool> fallBackShareToVp8(
  ShareRepublisher share,
  VideoCodecSelector codec,
  String reason,
) async {
  AppLog.info(LogTag.voice, 'Screen share falls back to vp8: $reason');
  codec.forceSoftware();
  try {
    await share.unpublishKeepingCapture();
    await share.republishAsVp8();
    return true;
  } on Object catch (e) {
    AppLog.info(LogTag.voice, 'Screen share vp8 republish failed: $e');
    await share.stopCapture();
    return false;
  }
}

/// Watches a fresh H.264 share and republishes it as VP8 on a software encoder.
void watchShareEncoder(
  lk.LocalParticipant participant,
  VideoCodecSelector codec,
  VideoCodecDecision decision,
) {
  final share = LiveKitShareRepublisher(participant);
  unawaited(
    checkEncoderFallback(
      source: VideoSource.screenShare,
      track: share.track,
      decision: decision,
      onNoFrames: codec.reportNoFrames,
      onFallback: (reason) async {
        await fallBackShareToVp8(share, codec, reason);
      },
    ),
  );
}

class LiveKitShareRepublisher implements ShareRepublisher {
  LiveKitShareRepublisher(this._participant);

  final lk.LocalParticipant _participant;

  lk.LocalTrackPublication<lk.LocalVideoTrack>? get _publication =>
      _participant.getTrackPublicationBySource(lk.TrackSource.screenShareVideo)
          as lk.LocalTrackPublication<lk.LocalVideoTrack>?;

  lk.LocalVideoTrack? _held;

  lk.LocalVideoTrack? track() => _publication?.track;

  @override
  Future<void> unpublishKeepingCapture() async {
    final publication = _publication;
    if (publication == null) return;
    _held = publication.track;
    // ignore: invalid_use_of_internal_member
    final engine = _participant.room.engine;
    final original = engine.roomOptions;
    // LiveKit stops the track on unpublish only through this room-wide option.
    engine.roomOptions = original.copyWith(stopLocalTrackOnUnpublish: false);
    try {
      await _participant.removePublishedTrack(publication.sid);
    } finally {
      engine.roomOptions = original;
    }
  }

  @override
  Future<void> republishAsVp8() async {
    final track = _held;
    if (track == null) return;
    final last = track.lastPublishOptions;
    await _participant.publishVideoTrack(
      track,
      publishOptions: (last ?? const lk.VideoPublishOptions()).copyWith(
        videoCodec: VideoCodec.vp8.wire,
        backupVideoCodec: const lk.BackupVideoCodec(enabled: false),
      ),
    );
  }

  @override
  Future<void> stopCapture() async => _held?.stop();
}
