// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share whose encoder sends nothing is stopped whole, its audio and platform
/// capture included, and the sharer's side is told once.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/screen_share_local.dart';
import 'package:slimm_rtc/src/video_codec_selector.dart';
import 'package:slimm_rtc/src/voice_session_screen_share.dart';

import 'support/fake_share_audio_graph.dart';
import 'support/session_fakes.dart';

class _Bridge implements BroadcastBridge {
  int stops = 0;

  @override
  bool get usesBroadcastExtension => false;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> requestStop() async => stops++;

  @override
  set autoPublishEnabled(bool enabled) {}

  @override
  Stream<bool> get broadcastingChanges => const Stream.empty();
}

class _Sources extends Fake implements DesktopSources {
  @override
  bool get sourcePickerUseful => true;

  @override
  Stream<String> get captureErrors => const Stream.empty();

  @override
  Future<List<ScreenShareSource>> list() async => const [
        ScreenShareSource(id: '0', name: 'Screen 1'),
        ScreenShareSource(id: '200', name: 'Notes', isWindow: true),
      ];

  @override
  Stream<String> get capturePaused => const Stream.empty();

  @override
  Stream<String> get captureResumed => const Stream.empty();
}

const _request = ShareRequest(ScreenShareQuality.standard, null, true, null);
const _screen = ShareRequest(ScreenShareQuality.standard, '0', false, null);
const _window = ShareRequest(ScreenShareQuality.standard, '200', false, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Bridge bridge;
  late ShareAudioIsolation isolation;
  late ConnectlessRoom? room;
  late VoiceScreenShare share;
  late int told;
  late bool windows;

  setUp(() {
    bridge = _Bridge();
    isolation = ShareAudioIsolation(graph: FakeShareAudioGraph());
    room = ConnectlessRoom();
    windows = false;
    share = VoiceScreenShare(
      VoiceScreenShareHost(
        room: () => room,
        noteError: (_) {},
        refresh: () {},
        reported: <T>(action, fallback, run) => run(),
        mayPublish: () => true,
      ),
      broadcast: bridge,
      desktopSources: _Sources(),
      isolation: isolation,
      codec: VideoCodecSelector(),
      isWindows: () => windows,
    );
    addTearDown(share.dispose);
    told = 0;
    share.sentNothing.listen((_) => told++);
  });

  test('its audio mix and capture end with it, and it is said once', () async {
    expect(await isolation.begin(), isTrue);
    share.sourceWatch.running(_request);

    await share.endSilentShare(_request);
    await pumpEventQueue();

    expect(isolation.active, isFalse);
    expect(bridge.stops, 1);
    expect(share.sourceWatch.request, isNull);
    expect(told, 1);
  });

  test('a share whose call is already over is not reported', () async {
    room = null;

    await share.endSilentShare(_request);
    await pumpEventQueue();

    expect(told, 0);
  });

  group('after the encoder sent nothing', () {
    Future<void> endRunning(ShareRequest request) async {
      await share.sources();
      share.sourceWatch.running(request);
      share.watch.watch(request, ScreenShareOutcome.started);
      await share.endSilentShare(request);
      await pumpEventQueue();
    }

    test('a Windows window share is left to restart by itself', () async {
      windows = true;
      await endRunning(_window);

      expect(share.watch.restartsSilentShare, isTrue);
      expect(share.sourceWatch.request, _window);
      expect(bridge.stops, 0);
      expect(told, 0);
    });

    test('a Windows screen share ends', () async {
      windows = true;
      await endRunning(_screen);

      expect(share.sourceWatch.request, isNull);
      expect(told, 1);
    });

    test('a window share elsewhere ends', () async {
      await endRunning(_window);

      expect(share.sourceWatch.request, isNull);
      expect(told, 1);
    });
  });
}
