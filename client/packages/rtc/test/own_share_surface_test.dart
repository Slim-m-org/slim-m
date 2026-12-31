// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer's own row says what they share, as everybody else's does.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/start_bitrate_room.dart';
import 'package:slimm_rtc/src/voice_roster_snapshot.dart';

import 'support/native_peer.dart';
import 'support/unserved_room.dart';

class _Track extends Fake implements rtc.MediaStreamTrack {
  @override
  final String id = 'share';
  @override
  final String kind = 'video';
  @override
  bool enabled = true;
  @override
  rtc.StreamTrackCallback? onEnded;
  @override
  rtc.StreamTrackCallback? onMute;
  @override
  rtc.StreamTrackCallback? onUnMute;
}

class _Stream extends Fake implements rtc.MediaStream {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final surface in ShareSurface.values) {
    test('our own share of a ${surface.noun}', () async {
      NativePeers().install();
      final room = buildRoomWithStartBitrate(const lk.RoomOptions());
      final me = await joinUnserved(room);
      me.addTrackPublication(
        lk.LocalTrackPublication<lk.LocalVideoTrack>(
          participant: me,
          info: lk_models.TrackInfo(
            sid: 'TR_share',
            name: surface.trackName ?? 'screen_share',
            type: lk_models.TrackType.VIDEO,
            source: lk_models.TrackSource.SCREEN_SHARE,
          ),
          track: lk.LocalVideoTrack(
            lk.TrackSource.screenShareVideo,
            _Stream(),
            _Track(),
            const lk.ScreenShareCaptureOptions(),
          ),
        ),
      );
      final own = snapshotParticipants(room).single;
      expect(own.isScreenSharing, isTrue);
      expect(own.shareSurface, surface);
    });
  }
}
