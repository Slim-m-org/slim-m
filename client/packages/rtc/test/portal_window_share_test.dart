// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share under Wayland waits for the portal's chooser, and is published as what was picked.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/portal_share_choice.dart';
import 'package:slimm_rtc/src/screen_share_local.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/voice_session_screen_share.dart';

import 'support/fake_share_audio_graph.dart';
import 'support/session_fakes.dart';

class _Sources extends Fake implements DesktopSources {
  final errors = StreamController<String>.broadcast(sync: true);

  @override
  bool get sourcePickerUseful => false;

  @override
  Stream<String> get captureErrors => errors.stream;

  @override
  Stream<String> get capturePaused => const Stream.empty();

  @override
  Stream<String> get captureResumed => const Stream.empty();
}

class _Bridge extends Fake implements BroadcastBridge {
  @override
  bool get usesBroadcastExtension => false;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> requestStop() async {}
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

class _Sharer extends SessionMe {
  _Sharer() : super('me', [], null, false, 0);

  _Publication? published;
  final names = <String?>[];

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
    names.add(publishOptions?.name);
    return published = _Publication(track);
  }

  @override
  Future<lk.LocalTrackPublication?> setScreenShareEnabled(
    bool enabled, {
    bool? captureScreenAudio,
    lk.ScreenShareCaptureOptions? screenShareCaptureOptions,
  }) async {
    if (!enabled) published = null;
    return null;
  }
}

class _Room extends ConnectlessRoom {
  _Room(this.me);

  final _Sharer me;

  @override
  lk.LocalParticipant? get localParticipant => me;
}

class _NoEncoder implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      const HardwareEncoderProbeResult.available('NVENC');
}

const _channel = MethodChannel('FlutterWebRTC.Method');
const _texture = EventChannel('FlutterWebRTC/Texture7');
const _request = ShareRequest(ScreenShareQuality.standard, '1', false, null);

/// Real time: cancelling the renderer's event stream never completes on a fake clock.
Future<void> _wait([int milliseconds = 450]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? choice;
  late _Sharer me;
  late _Sources sources;
  late VoiceScreenShare sharing;

  setUp(() {
    choice = 'waiting';
    me = _Sharer();
    sources = _Sources();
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
        'portalShareChoice' => choice,
        _ => null,
      },
    );
    messenger.setMockStreamHandler(
      _texture,
      MockStreamHandler.inline(
        onListen: (_, sink) => sink.success({
          'event': 'didTextureChangeVideoSize',
          'width': 640,
          'height': 480,
        }),
      ),
    );
    final room = _Room(me);
    sharing = VoiceScreenShare(
      VoiceScreenShareHost(
        room: () => room,
        noteError: (_) {},
        refresh: () {},
        reported: <T>(action, fallback, run) => run(),
        mayPublish: () => true,
      ),
      broadcast: _Bridge(),
      desktopSources: sources,
      isolation: ShareAudioIsolation(graph: FakeShareAudioGraph()),
      codec: VideoCodecSelector(
        probe: _NoEncoder(),
        platform: VideoPlatform.linux,
      ),
      isWindows: () => false,
    );
    addTearDown(() {
      sharing.dispose();
      messenger.setMockMethodCallHandler(_channel, null);
      messenger.setMockStreamHandler(_texture, null);
    });
  });

  test('nothing is published before the chooser is answered', () async {
    final start = sharing.setEnabled(true, _request);
    await _wait();
    expect(me.names, isEmpty);
    expect(localShareSurface.value, isNull);

    choice = 'window';
    expect(await start, ScreenShareOutcome.started);
    expect(me.names, ['share-window']);
    expect(localShareSurface.value, ShareSurface.window);

    await sharing.setEnabled(false, _request);
    expect(localShareSurface.value, isNull);
  });

  test('a picked monitor is published as a screen', () async {
    choice = 'monitor';
    expect(
        await sharing.setEnabled(true, _request), ScreenShareOutcome.started);
    expect(ShareSurface.fromTrackName(me.names.single), ShareSurface.screen);
    expect(localShareSurface.value, ShareSurface.screen);
  });

  test('a plugin that cannot tell is not waited for', () async {
    choice = null;
    expect(
        await sharing.setEnabled(true, _request), ScreenShareOutcome.started);
    expect(localShareSurface.value, isNull);
  });

  test('a chooser that is closed publishes nothing and is no error', () async {
    final lost = <bool>[];
    sharing.sourceWatch.lost.listen(lost.add);
    final start = sharing.setEnabled(true, _request);
    await _wait(100);
    sources.errors.add('1');

    expect(await start, ScreenShareOutcome.stopped);
    await pumpEventQueue();
    expect(me.names, isEmpty);
    expect(lost, [false]);
  });

  test('a stop while the chooser is open publishes nothing', () async {
    final start = sharing.setEnabled(true, _request);
    await _wait(100);
    await sharing.setEnabled(false, _request);
    choice = 'window';

    expect(await start, ScreenShareOutcome.stopped);
    await _wait();
    expect(me.names, isEmpty);
    expect(localShareSurface.value, isNull);
  });

  test('a chooser nobody answers is waited for however long it is open', () {
    fakeAsync((async) {
      final portal = PortalShareChoice();
      ShareSurface? answer;
      portal.wait(abandoned: () => false).then((it) => answer = it);
      async.elapse(const Duration(minutes: 10));
      expect(answer, isNull);

      choice = 'window';
      async.elapse(const Duration(seconds: 1));
      expect(answer, ShareSurface.window);
      portal.forget();
    });
  });
}
