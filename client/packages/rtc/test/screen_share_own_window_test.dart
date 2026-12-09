// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share of the app's own window is never torn down while that window is hidden.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/screen_share_local.dart';
import 'package:slimm_rtc/src/screen_share_source_watch.dart';
import 'package:slimm_rtc/src/screen_share_watch.dart';

const _own = ScreenShareSource(
  id: '100',
  name: ownMainWindowTitle,
  isWindow: true,
  isOwnWindow: true,
);
const _other = ScreenShareSource(id: '200', name: 'Notes', isWindow: true);
const _screen = ScreenShareSource(id: '0', name: 'Screen 1');

ShareRequest _request(ScreenShareSource source) =>
    ShareRequest(ScreenShareQuality.standard, source.id, false, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('restarting a frozen capture', () {
    late List<bool> applied;
    late bool hidden;
    late ScreenShareWatch watch;

    setUp(() {
      applied = [];
      hidden = false;
      watch = ScreenShareWatch(
        participant: () => null,
        isWindows: () => true,
        ownWindowHidden: () => hidden,
        apply: (enabled, request) async {
          applied.add(enabled);
          return ScreenShareOutcome.started;
        },
      )..noteSources([_screen, _own, _other]);
    });

    tearDown(() => watch.stop());

    Future<void> restartFor(ScreenShareSource source) async {
      watch.watch(_request(source), ScreenShareOutcome.started);
      await watch.restart();
    }

    test('leaves the own window alone while it is hidden', () async {
      hidden = true;
      await restartFor(_own);

      expect(applied, isEmpty);
    });

    test('restarts the own window once it is back on screen', () async {
      await restartFor(_own);

      expect(applied, [false, true]);
    });

    test('still restarts another window while the app is hidden', () async {
      hidden = true;
      await restartFor(_other);

      expect(applied, [false, true]);
    });

    test('still restarts a screen share while the app is hidden', () async {
      hidden = true;
      await restartFor(_screen);

      expect(applied, [false, true]);
    });
  });

  group('ending a share on purpose', () {
    late List<ShareRequest> stopped;
    late List<String> lost;
    late ShareSourceWatch watch;

    setUp(() {
      stopped = [];
      lost = [];
      watch = ShareSourceWatch(
        captureErrors: () => const Stream.empty(),
        stop: (request) async => stopped.add(request),
      )..lost.listen(lost.add);
    });

    tearDown(() => watch.dispose());

    test('stops the running share without calling its source lost', () async {
      final request = _request(_own);
      watch.running(request);

      await watch.end();
      await pumpEventQueue();

      expect(stopped, [request]);
      expect(lost, isEmpty);
      expect(watch.request, isNull);
    });

    test('does nothing when no share is running', () async {
      await watch.end();

      expect(stopped, isEmpty);
    });
  });

  group('listing sources', () {
    const channel = MethodChannel('FlutterWebRTC.Method');

    Future<List<ScreenShareSource>> list({required bool windows}) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'getDesktopSources') return null;
        return {
          'sources': [
            for (final (id, name) in [('100', 'slim-m'), ('200', 'Notes')])
              {
                'id': id,
                'name': name,
                'type': 'window',
                'thumbnailSize': {'width': 0, 'height': 0},
              },
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      return WebrtcDesktopSources(isLinux: false, isWindows: windows).list();
    }

    test('on Windows the main window is marked as the app\'s own', () async {
      final sources = await list(windows: true);

      expect(
        {for (final s in sources) s.name: s.isOwnWindow},
        {'slim-m': true, 'Notes': false},
      );
    });

    test('off Windows no window is marked', () async {
      final sources = await list(windows: false);

      expect(sources.any((s) => s.isOwnWindow), isFalse);
    });
  });
}
