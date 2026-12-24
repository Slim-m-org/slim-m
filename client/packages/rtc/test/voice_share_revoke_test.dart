// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Losing Speak ends the screen share too, whatever stage it was at, and no
/// later grant or broadcast start brings it back.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/screen_share_local.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/voice_session_screen_share.dart';

import 'support/fake_share_audio_graph.dart';
import 'support/session_fakes.dart';

class _Bridge implements BroadcastBridge {
  final changes = StreamController<bool>.broadcast(sync: true);
  int stops = 0;

  @override
  bool usesBroadcastExtension = false;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> requestStop() async => stops++;

  @override
  set autoPublishEnabled(bool enabled) {}

  @override
  Stream<bool> get broadcastingChanges => changes.stream;
}

class _Sources extends Fake implements DesktopSources {
  @override
  Stream<String> get captureErrors => const Stream.empty();
}

class _Share extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _Share(this._me);
  final _Me _me;

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  bool get muted => !_me.sharing;

  @override
  lk.LocalVideoTrack? get track {
    _me.trackReads++;
    return null;
  }
}

/// A participant whose share goes on and off as asked, holding a start on [gate].
class _Me extends Fake implements lk.LocalParticipant {
  bool sharing = false;
  bool starts = true;
  Completer<void>? gate;
  int trackReads = 0;
  final asks = <bool>[];

  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
      get videoTrackPublications => [_Share(this)];

  // A published share keeps the publish on livekit's own path, off the capture plugin.
  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(
          lk.TrackSource source) =>
      _Share(this);

  @override
  Future<lk.LocalTrackPublication?> setScreenShareEnabled(
    bool enabled, {
    bool? captureScreenAudio,
    lk.ScreenShareCaptureOptions? screenShareCaptureOptions,
  }) async {
    asks.add(enabled);
    if (enabled) await gate?.future;
    sharing = enabled && starts;
    return null;
  }
}

class _Room extends ConnectlessRoom {
  final me = _Me();

  @override
  lk.LocalParticipant? get localParticipant => me;
}

const _request = ShareRequest(ScreenShareQuality.standard, null, false, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Bridge bridge;
  late _Room room;
  late VoiceScreenShare share;
  late bool mayPublish;
  late List<Object> errors;

  setUp(() {
    bridge = _Bridge();
    room = _Room();
    mayPublish = true;
    errors = [];
    share = VoiceScreenShare(
      VoiceScreenShareHost(
        room: () => room,
        noteError: errors.add,
        refresh: () {},
        reported: <T>(action, fallback, run) => run(),
        mayPublish: () => mayPublish,
      ),
      broadcast: bridge,
      desktopSources: _Sources(),
      isolation: ShareAudioIsolation(graph: FakeShareAudioGraph()),
      codec: VideoCodecSelector(),
      isWindows: () => false,
    );
    addTearDown(share.dispose);
  });

  test('a running share is stopped', () async {
    expect(await share.setEnabled(true, _request), ScreenShareOutcome.started);

    await share.revoke();

    expect(room.me.asks, [true, false]);
    expect(room.me.sharing, isFalse);
    expect(share.sourceWatch.request, isNull);
    expect(bridge.stops, 1);
  });

  test('a share still starting does not outlive the revoke', () async {
    room.me.gate = Completer<void>();
    final starting = share.setEnabled(true, _request);
    await pumpEventQueue();

    await share.revoke();
    room.me.gate!.complete();

    expect(await starting, ScreenShareOutcome.stopped);
    expect(room.me.sharing, isFalse);
    expect(share.sourceWatch.request, isNull);
  });

  test('a broadcast that starts after the revoke publishes nothing', () async {
    bridge.usesBroadcastExtension = true;
    room.me.starts = false;
    expect(await share.setEnabled(true, _request),
        ScreenShareOutcome.pendingBroadcast);

    await share.revoke();
    bridge.changes.add(true);
    await pumpEventQueue();

    expect(room.me.asks, [true, false]);
  });

  test('a share a full restart republishes after the revoke is stopped',
      () async {
    await share.setEnabled(true, _request);
    await share.onPublished();
    expect(room.me.sharing, isTrue, reason: 'its own publish is left alone');

    await share.revoke();
    room.me.sharing = true;
    await share.onPublished();

    expect(room.me.sharing, isFalse);
  });

  test('a published share has its size followed until it ends', () {
    fakeAsync((async) {
      share.setEnabled(true, _request);
      async.flushMicrotasks();
      share.onPublished();
      final before = room.me.trackReads;
      async.elapse(const Duration(seconds: 6));
      expect(room.me.trackReads, greaterThan(before));

      share.setEnabled(false, _request);
      async.flushMicrotasks();
      final after = room.me.trackReads;
      async.elapse(const Duration(seconds: 6));
      expect(room.me.trackReads, after);
    });
  });

  test('a share the SFU already dropped still ends the recording', () async {
    await share.setEnabled(true, _request);
    room.me.sharing = false;

    await share.revoke();

    expect(bridge.stops, 1);
    expect(share.sourceWatch.request, isNull);
  });

  test('without Speak a share is refused and says why', () async {
    mayPublish = false;

    expect(await share.setEnabled(true, _request), ScreenShareOutcome.failed);
    expect(room.me.asks, isEmpty);
    expect(errors.single, isA<PublishNotAllowed>());
  });
}
