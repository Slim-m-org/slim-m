// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real share, published through the session with fake capture streams: the
/// pause watch has to be wired to each step of it.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/screen_share_local.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/voice_session_screen_share.dart';

import 'support/fake_share_audio_graph.dart';
import 'support/session_fakes.dart';

class _Bridge implements BroadcastBridge {
  @override
  bool get usesBroadcastExtension => false;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> requestStop() async {}

  @override
  set autoPublishEnabled(bool enabled) {}

  @override
  Stream<bool> get broadcastingChanges => const Stream.empty();
}

class _Sources extends Fake implements DesktopSources {
  final errors = StreamController<String>.broadcast(sync: true);
  final paused = StreamController<String>.broadcast(sync: true);
  final resumed = StreamController<String>.broadcast(sync: true);

  @override
  Stream<String> get captureErrors => errors.stream;

  @override
  Stream<String> get capturePaused => paused.stream;

  @override
  Stream<String> get captureResumed => resumed.stream;
}

class _Publication extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _Publication(this.track);

  @override
  final lk.LocalVideoTrack track;

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  bool get muted => false;
}

/// Publishes without a server; the track has no sender, so no frame is ever counted.
class _Sharer extends SessionMe {
  _Sharer() : super('me', [], null, false, 0);

  _Publication? published;
  int stops = 0;

  /// What the capturer says while the share is still being published.
  void Function()? whilePublishing;

  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
      get videoTrackPublications => [if (published != null) published!];

  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(lk.TrackSource s) =>
      s == lk.TrackSource.screenShareVideo ? published : null;

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async {
    whilePublishing?.call();
    return published = _Publication(track);
  }

  @override
  Future<lk.LocalTrackPublication?> setScreenShareEnabled(
    bool enabled, {
    bool? captureScreenAudio,
    lk.ScreenShareCaptureOptions? screenShareCaptureOptions,
  }) async {
    if (!enabled) {
      stops++;
      published = null;
    }
    return null;
  }
}

class _Room extends ConnectlessRoom {
  _Room(this.me);

  final _Sharer me;

  @override
  lk.LocalParticipant? get localParticipant => me;
}

class _Nvenc implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      const HardwareEncoderProbeResult.available('NVENC');
}

const _channel = MethodChannel('FlutterWebRTC.Method');
const _texture = EventChannel('FlutterWebRTC/Texture7');

/// A capture whose first frame is 1920x1080, so the share is measured to have a picture.
void _fakeCapture() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _channel,
    (call) async => switch (call.method) {
      'getDisplayMedia' => {
          'streamId': 's',
          'audioTracks': <Object>[],
          'videoTracks': [
            {'id': 'v', 'label': 'v', 'kind': 'video', 'enabled': true},
          ],
        },
      'createVideoRenderer' => {'textureId': 7},
      _ => null,
    },
  );
  messenger.setMockStreamHandler(
    _texture,
    MockStreamHandler.inline(
      onListen: (_, sink) => sink.success(
        {'event': 'didTextureChangeVideoSize', 'width': 1920, 'height': 1080},
      ),
    ),
  );
  addTearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockStreamHandler(_texture, null);
  });
}

const _request = ShareRequest(ScreenShareQuality.standard, '1', false, null);

/// Real time: cancelling the renderer's event stream never completes on a fake clock.
Future<void> _wait([int milliseconds = 300]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

/// Past the pause watch's grace.
Future<void> _pastGrace() => _wait(1400);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Sharer me;
  late _Sources sources;

  setUp(() {
    _fakeCapture();
    me = _Sharer();
    sources = _Sources();
  });

  VoiceScreenShare share() {
    final share = VoiceScreenShare(
      VoiceScreenShareHost(
        room: () => _Room(me),
        noteError: (_) {},
        refresh: () {},
        reported: <T>(action, fallback, run) => run(),
        mayPublish: () => true,
      ),
      broadcast: _Bridge(),
      desktopSources: sources,
      isolation: ShareAudioIsolation(graph: FakeShareAudioGraph()),
      codec: VideoCodecSelector(probe: _Nvenc(), platform: VideoPlatform.linux),
      isWindows: () => false,
    );
    addTearDown(share.dispose);
    return share;
  }

  test('pause, leave and share again, through the session', () async {
    final session = VoiceSession(
      roomFactory: () => _Room(me),
      micPort: CountingMic(),
      audioDevices: NoDevices(),
      broadcast: _Bridge(),
      desktopSources: sources,
      liveOutput: (room, device) async {},
      inputGate: InputGateMonitor.disabled(),
    );
    final states = <SharePauseState>[];
    session.screenSharePause.listen(states.add);

    Future<void> joinAndShare() async {
      await session.join(url: 'wss://a.invalid', token: 't');
      final outcome = await session.setScreenShareEnabled(true, sourceId: '1');
      expect(outcome, ScreenShareOutcome.started);
    }

    await joinAndShare();
    sources.paused.add('1');
    await _pastGrace();
    expect(states, [SharePauseState.paused]);

    await session.leave();
    await _wait();
    expect(states, [SharePauseState.paused, SharePauseState.none]);
    sources.paused.add('1');
    await _pastGrace();
    expect(states, hasLength(2), reason: 'a left call watches nothing');

    me.published = null;
    await joinAndShare();
    sources.paused.add('1');
    await _pastGrace();
    sources.resumed.add('1');
    await _wait();
    expect(states.sublist(2), [SharePauseState.paused, SharePauseState.none]);

    await session.dispose();
  });

  test('the encoder is not judged while the source is silent', () async {
    final sharing = share();
    var told = 0;
    sharing.sentNothing.listen((_) => told++);
    me.whilePublishing = () => sources.paused.add('1');

    await sharing.setEnabled(true, _request);
    await _wait(10000);
    expect(told, 0);
    expect(me.published, isNotNull);

    sources.resumed.add('1');
    await _wait(10000);
    expect(told, 1, reason: 'an encoder that never sends still ends it');
  });

  test('a chooser cancelled before the share returns ends it', () async {
    final sharing = share();
    final lost = <String>[];
    sharing.sourceWatch.lost.listen(lost.add);
    var told = 0;
    sharing.sentNothing.listen((_) => told++);
    me.whilePublishing = () {
      sources.paused.add('1');
      sources.errors.add('1');
    };

    final outcome = await sharing.setEnabled(true, _request);
    expect(outcome, ScreenShareOutcome.stopped);
    expect(me.published, isNull);
    expect(me.stops, 1);
    await pumpEventQueue();
    expect(lost, ['1']);
    expect(sharing.pause.sourceSilent, isFalse);
    expect(sharing.sourceWatch.request, isNull);
    await _wait(9000);
    expect(told, 0);
    expect(sharing.pause.state, SharePauseState.none);
  });

  test('a start that returns late leaves the next share watched', () async {
    final sharing = share();
    final first = sharing.setEnabled(true, _request);
    await sharing.setEnabled(false, _request);
    final second = sharing.setEnabled(true, _request);
    await first;
    await second;

    sources.paused.add('1');
    await _pastGrace();
    expect(sharing.pause.state, SharePauseState.paused);
    sources.errors.add('1');
    await _wait();
    expect(me.published, isNull, reason: 'its errors are still heard');
  });
}
