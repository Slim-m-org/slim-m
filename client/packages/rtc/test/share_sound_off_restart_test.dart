// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share whose sound was switched off is captured again without it being heard.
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

class _Sources extends Fake implements DesktopSources {
  @override
  bool get sourcePickerUseful => true;

  @override
  Stream<String> get captureErrors => const Stream.empty();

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

class _Video extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  _Video(this.track);

  @override
  final lk.LocalVideoTrack track;

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareVideo;

  @override
  bool get muted => false;
}

class _Audio extends Fake
    implements lk.LocalTrackPublication<lk.LocalAudioTrack> {
  _Audio(this.track);

  @override
  final lk.LocalAudioTrack track;

  @override
  lk.TrackSource get source => lk.TrackSource.screenShareAudio;

  @override
  bool get muted => track.muted;

  @override
  Future<void> mute({bool stopOnMute = true}) async =>
      await track.mute(stopOnMute: stopOnMute);

  @override
  Future<void> unmute({bool stopOnMute = true}) async =>
      await track.unmute(stopOnMute: stopOnMute);
}

class _Sharer extends SessionMe {
  _Sharer() : super('me', [], null, false, 0);

  _Video? video;
  _Audio? audio;

  /// Whether the sound was on as each share's audio was published.
  final publishedHeard = <bool>[];

  /// Whether the captured track itself still carried sound as it was published, whatever the app calls it.
  final publishedLive = <bool>[];

  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
      get videoTrackPublications => [if (video != null) video!];

  @override
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>>
      get audioTrackPublications => [if (audio != null) audio!];

  @override
  lk.LocalTrackPublication? getTrackPublicationBySource(lk.TrackSource s) =>
      s == lk.TrackSource.screenShareVideo ? video : null;

  @override
  Future<lk.LocalTrackPublication<lk.LocalVideoTrack>> publishVideoTrack(
    lk.LocalVideoTrack track, {
    lk.VideoPublishOptions? publishOptions,
  }) async =>
      video = _Video(track);

  @override
  Future<lk.LocalTrackPublication<lk.LocalAudioTrack>> publishAudioTrack(
    lk.LocalAudioTrack track, {
    lk.AudioPublishOptions? publishOptions,
  }) async {
    publishedHeard.add(!track.muted);
    publishedLive.add(track.mediaStreamTrack.enabled);
    // The real publish starts the track, and only a started one can be enabled again.
    await track.start();
    return audio = _Audio(track);
  }

  @override
  Future<lk.LocalTrackPublication?> setScreenShareEnabled(
    bool enabled, {
    bool? captureScreenAudio,
    lk.ScreenShareCaptureOptions? screenShareCaptureOptions,
  }) async {
    if (!enabled) {
      video = null;
      audio = null;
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

class _NoEncoder implements HardwareEncoderProbe {
  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      const HardwareEncoderProbeResult.available('NVENC');
}

const _channel = MethodChannel('FlutterWebRTC.Method');
const _texture = EventChannel('FlutterWebRTC/Texture7');
const _request = ShareRequest(ScreenShareQuality.standard, '1', true, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Sharer me;
  late VoiceScreenShare sharing;

  setUp(() {
    me = _Sharer();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Map<String, Object> track(String kind) =>
        {'id': kind, 'label': kind, 'kind': kind, 'enabled': true};
    messenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'getDisplayMedia' => {
            'streamId': 's',
            'audioTracks': [track('audio')],
            'videoTracks': [track('video')],
          },
        'createVideoRenderer' => {'textureId': 7},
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
      desktopSources: _Sources(),
      isolation: ShareAudioIsolation(graph: FakeShareAudioGraph()),
      codec: VideoCodecSelector(
        probe: _NoEncoder(),
        platform: VideoPlatform.linux,
      ),
      isWindows: () => true,
    );
    addTearDown(() {
      sharing.dispose();
      messenger.setMockMethodCallHandler(_channel, null);
      messenger.setMockStreamHandler(_texture, null);
    });
  });

  test('control: a capture started again keeps its sound on', () async {
    expect(
        await sharing.setEnabled(true, _request), ScreenShareOutcome.started);
    await sharing.watch.restart();
    expect(me.publishedHeard, [true, true]);
    expect(sharing.audioMuted, isFalse);
  });

  test('a silent window share restarted by itself stays silent', () async {
    await sharing.setEnabled(true, _request);
    expect(await sharing.setAudioMuted(true), isTrue);
    await sharing.watch.restart();
    expect(me.publishedHeard, [true, false]);
    expect(sharing.audioMuted, isTrue);
  });

  test('the capture itself is silent when a switched-off share starts again',
      () async {
    await sharing.setEnabled(true, _request);
    await sharing.setAudioMuted(true);
    await sharing.watch.restart();
    expect(me.publishedLive, [true, false]);
  });

  test('switching the sound back on enables the capture again', () async {
    await sharing.setEnabled(true, _request);
    await sharing.setAudioMuted(true);
    await sharing.watch.restart();
    await sharing.setAudioMuted(false);
    expect(me.audio!.track.mediaStreamTrack.enabled, isTrue);
  });

  test('a share started anew has its sound again', () async {
    await sharing.setEnabled(true, _request);
    await sharing.setAudioMuted(true);
    await sharing.setEnabled(false, _request);
    sharing.forgetSoundOff();
    await sharing.setEnabled(true, _request);
    expect(me.publishedHeard, [true, true]);
  });
}
