// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The camera's move to VP8 on a live room: it ends as the last press asked,
/// with one capture open at most, and opens nothing for a call that was left.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports, the sender stats type is not exported
import 'package:livekit_client/src/stats/stats.dart' show VideoSenderStats;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/voice_session_camera.dart';
import 'package:slimm_rtc/src/voice_session_screen_share.dart';

import 'support/session_fakes.dart';

class _SoftwareTrack extends Fake implements lk.LocalVideoTrack {
  _SoftwareTrack(this.currentOptions);

  @override
  lk.VideoCaptureOptions currentOptions;

  @override
  bool get muted => false;

  @override
  Future<List<VideoSenderStats>> getSenderStats() async =>
      [VideoSenderStats('s', 0)..encoderImplementation = 'OpenH264'];

  @override
  Future<bool> stop() async => true;
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _Publication(this.track);

  @override
  final _SoftwareTrack track;

  @override
  bool muted = false;

  @override
  String get sid => 'camera';
}

/// One camera publication, as livekit keeps it: dropped at once by an unpublish.
class _Me extends Fake implements lk.LocalParticipant {
  _Publication? camera;
  bool closed = false;
  Completer<void>? unpublishGate;

  bool get live => camera?.muted == false;

  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
          lk.TrackSource source) =>
      camera;

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async {
    if (closed) throw StateError('cannot publish track when not connected');
    expect(camera, isNull, reason: 'a second camera beside the first');
    return camera = _Publication(track as _SoftwareTrack);
  }

  @override
  Future<lk.LocalTrackPublication?> setCameraEnabled(
    bool enabled, {
    lk.CameraCaptureOptions? cameraCaptureOptions,
  }) async =>
      camera?..muted = !enabled;

  @override
  Future<void> removePublishedTrack(String trackSid,
      {bool notify = true}) async {
    camera = null;
    await unpublishGate?.future;
  }
}

class _Room extends ConnectlessRoom {
  final me = _Me();

  @override
  lk.LocalParticipant? get localParticipant => me;
}

class _Hardware implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      const HardwareEncoderProbeResult.available('NVENC');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Room room;
  late lk.Room? current;
  late VoiceCamera camera;
  late List<_SoftwareTrack> opened;
  late List<Object> errors;
  Completer<void>? openGate;

  setUp(() {
    room = _Room();
    current = room;
    opened = [];
    errors = [];
    openGate = null;
    camera = VoiceCamera(
      VoiceScreenShareHost(
        room: () => current,
        noteError: errors.add,
        refresh: () {},
        reported: <T>(action, fallback, run) => run(),
        mayPublish: () => true,
      ),
      ValueNotifier(lk.AdaptiveStreamPixelDensity.auto),
      codec: VideoCodecSelector(
        probe: _Hardware(),
        platform: VideoPlatform.linux,
      ),
      connecting: () => false,
      createTrack: (options) async {
        final track = _SoftwareTrack(options);
        opened.add(track);
        await openGate?.future;
        return track;
      },
    );
  });

  /// A live H.264 camera at the moment its encoder is found to be software.
  void untilTheMove(FakeAsync async) {
    async.flushMicrotasks();
    unawaited(camera.trySetEnabled(true));
    async.flushMicrotasks();
    expect(room.me.live, isTrue);
    async.elapse(const Duration(seconds: 2));
  }

  test('the camera is on again once it moved', () {
    fakeAsync((async) {
      untilTheMove(async);

      expect(opened, hasLength(2));
      expect(room.me.live, isTrue);
    });
  });

  for (final phase in ['unpublish', 'reopen']) {
    void press(FakeAsync async, List<bool> asks) {
      final gate = Completer<void>();
      if (phase == 'unpublish') room.me.unpublishGate = gate;
      async.flushMicrotasks();
      unawaited(camera.trySetEnabled(true));
      async.flushMicrotasks();
      if (phase == 'reopen') openGate = gate;
      async.elapse(const Duration(seconds: 2));

      final answers = <bool>[];
      for (final on in asks) {
        unawaited(camera.trySetEnabled(on).then(answers.add));
        async.flushMicrotasks();
      }
      gate.complete();
      async.elapse(const Duration(seconds: 10));
      expect(answers, hasLength(asks.length));
      expect(answers.last, isTrue);
      expect(errors, isEmpty);
    }

    test('off and on again during the $phase leaves the camera on', () {
      fakeAsync((async) {
        press(async, [false, true]);

        expect(room.me.live, isTrue);
        expect(opened, hasLength(2), reason: 'one capture per publication');
      });
    });

    test('off during the $phase leaves the camera off', () {
      fakeAsync((async) {
        press(async, [false]);

        expect(room.me.live, isFalse);
      });
    });
  }

  test('a call left during the unpublish opens no camera', () {
    fakeAsync((async) {
      room.me.unpublishGate = Completer<void>();
      untilTheMove(async);

      current = null;
      room.me.closed = true;
      camera.cancelJoin();
      room.me.unpublishGate!.complete();
      async.elapse(const Duration(seconds: 10));

      expect(opened, hasLength(1));
    });
  });

  test('a call left for another one opens no camera in the old room', () {
    fakeAsync((async) {
      room.me.unpublishGate = Completer<void>();
      untilTheMove(async);

      final next = _Room();
      current = next;
      room.me.closed = true;
      camera.cancelJoin();
      unawaited(camera.trySetEnabled(true));
      async.flushMicrotasks();
      expect(next.me.live, isTrue, reason: 'the old move holds nothing up');
      room.me.unpublishGate!.complete();
      async.flushMicrotasks();

      expect(opened, hasLength(2));
      expect(next.me.live, isTrue);
    });
  });
}
