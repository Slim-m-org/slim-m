// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone's send bitrate in a live call, changed on the sender itself.
///
/// `setParameters` reconfigures the running encoder, so nothing is republished,
/// the capture is not touched and there is no gap.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'audio_publish_options.dart';
import 'voice_log.dart';

class MicBitrate {
  MicBitrate(this._room, {this.log});

  final lk.Room? Function() _room;
  final VoiceLog? log;

  bool _studio = false;

  Future<void> setStudio(bool enabled) async {
    if (enabled == _studio) return;
    _studio = enabled;
    await _apply();
  }

  /// A join, a rejoin or a republish starts at the room's default again.
  void onRoomEvent(lk.RoomEvent event) {
    if (!_studio) return;
    if (event is lk.LocalTrackPublishedEvent &&
        event.publication.source == lk.TrackSource.microphone) {
      unawaited(_apply());
    }
  }

  Future<void> _apply() async {
    final target = _studio ? kStudioMicrophoneBitrate : kMicrophoneBitrate;
    final publications =
        _room()?.localParticipant?.audioTrackPublications ?? const [];
    for (final publication in publications) {
      if (publication.source != lk.TrackSource.microphone) continue;
      try {
        final sender = publication.track?.sender;
        if (sender == null) continue;
        final parameters = sender.parameters;
        final encodings = parameters.encodings;
        if (encodings == null || encodings.isEmpty) continue;
        for (final encoding in encodings) {
          encoding.maxBitrate = target;
        }
        final applied = await sender.setParameters(parameters);
        log?.call('voice-ns: microphone send bitrate $target'
            '${applied ? '' : ' refused'}');
      } on Object catch (error, stack) {
        AppLog.swallowed(
            LogTag.voice, 'Could not set the microphone bitrate', error, stack);
      }
    }
  }
}
