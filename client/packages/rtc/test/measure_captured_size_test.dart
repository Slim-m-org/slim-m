// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first frame's size is the picture as it is seen, also when a phone hands it over lying on its side.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/screen_share_source_size.dart';

class _Stream extends Fake implements rtc.MediaStream {
  @override
  String get id => 's';

  @override
  String get ownerTag => 'local';

  @override
  List<rtc.MediaStreamTrack> getVideoTracks() => const [];

  @override
  List<rtc.MediaStreamTrack> getAudioTracks() => const [];
}

typedef _Size = ({int width, int height});

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const method = MethodChannel('FlutterWebRTC.Method');
  const events = MethodChannel('FlutterWebRTC/Texture1');
  const global = MethodChannel('FlutterWebRTC.Event');

  void tell(Map<String, Object> event) =>
      unawaited(messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) {},
      ));

  setUp(() {
    messenger.setMockMethodCallHandler(global, (_) async => null);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      if (call.method == 'createVideoRenderer') return {'textureId': 1};
      return null;
    });
  });
  tearDown(() {
    for (final channel in [global, events, method]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  /// Sends one frame's events as the iOS renderer does: the buffer's size, then its rotation.
  Future<_Size?> measured(int? rotation) async {
    _Size? answer;
    final clock = FakeAsync();
    clock.run((_) => unawaited(measureCapturedSize(_Stream()).then((size) {
          answer = size;
        })));
    clock.elapse(const Duration(milliseconds: 90));
    clock.run((_) => tell({
          'event': 'didTextureChangeVideoSize',
          'id': 1,
          'width': 886,
          'height': 1920,
        }));
    // The poll at 100 ms sees the size alone.
    clock.elapse(const Duration(milliseconds: 20));
    if (rotation != null) {
      clock.run((_) => tell({
            'event': 'didTextureChangeRotation',
            'id': 1,
            'rotation': rotation,
          }));
    }
    clock.elapse(const Duration(milliseconds: 100));
    // The renderer's dispose completes on the real event loop.
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
      clock.flushMicrotasks();
    }
    return answer;
  }

  for (final (rotation, size) in [
    (null, (width: 886, height: 1920)),
    (0, (width: 886, height: 1920)),
    (90, (width: 1920, height: 886)),
    (180, (width: 886, height: 1920)),
    (270, (width: 1920, height: 886)),
  ]) {
    test('a frame turned by $rotation', () async {
      expect(await measured(rotation), size);
    });
  }
}
