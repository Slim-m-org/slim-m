// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer is told where viewers' marks show once per share, and again only when that changes.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/live_quality_restart.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_rtc/rtc.dart';

import '../voice/voice_controller_harness.dart';
import 'overlay_rig.dart';

const _onScreen = 'Viewers can draw on your screen.';
const _inApp = 'Viewers can draw. Look in slim-m to see their marks.';
const _screen = ScreenShareSource(id: 'screen-1', name: 'Screen 1');

/// Runs [body] with everything the sharer was told so far, oldest first.
void _told(
  void Function(FakeAsync async, OverlayRig rig, List<String> told) body, {
  OverlayRig Function()? rig,
}) => fakeAsync((async) {
  final made = (rig ?? () => OverlayRig(windows: true, source: _screen))();
  final told = <String>[];
  final seen = <Object>{};
  made.container.listen(toastsProvider, fireImmediately: true, (_, toasts) {
    for (final toast in toasts) {
      if (seen.add(toast.id)) told.add(toast.message);
    }
  });
  async.elapse(const Duration(milliseconds: 1));
  body(async, made, told);
  made.container.dispose();
  async.elapse(const Duration(minutes: 1));
});

void _wait(FakeAsync async) => async.elapse(const Duration(seconds: 1));

void main() {
  test('nothing is said before the desktop answers what it supports', () {
    // Made inside the fake clock, which also has to run what waits on it.
    late Completer<void> answer;
    _told(rig: () => OverlayRig(supportHold: answer = Completer<void>()), (
      async,
      rig,
      told,
    ) {
      _wait(async);
      expect(rig.sync.sent.last.allowed, isTrue);
      expect(told, isEmpty);
      answer.complete();
      _wait(async);
      expect(told, [_onScreen]);
    });
  });

  test('a new share says it again', () {
    _told((async, rig, told) {
      rig.voice.share.setScreenShare(false);
      _wait(async);
      rig.voice.share.setScreenShare(true, source: _screen);
      _wait(async);
      expect(rig.active, isTrue);
      expect(told, [_onScreen, _onScreen]);
    });
  });

  test('a changed quality restarts the share without saying it again', () {
    _told(
      rig: () => OverlayRig(
        windows: true,
        source: _screen,
        session: FakeSession(needsSource: true, sources: const [_screen]),
        overrides: [
          apiProvider.overrideWithValue(
            api.SlimmApi(
              baseUrl: Uri.parse('http://localhost:8080'),
              session: api.SessionStore(),
              httpClient: voiceApi(),
            ),
          ),
        ],
      ),
      (async, rig, told) {
        rig.container.read(liveQualityRestartProvider);
        rig.container
            .read(voiceSettingsControllerProvider.notifier)
            .setScreenShareFps(ScreenShareFps.fps15);
        _wait(async);
        _wait(async);
        expect(rig.sync.sent.map((s) => s.allowed), contains(false));
        expect(rig.overlay.shown, hasLength(2));
        expect(rig.active, isTrue);
        expect(told, [_onScreen]);
      },
    );
  });

  test(
    'losing the overlay to a monitor change is said, and getting it back',
    () {
      _told((async, rig, told) {
        rig.changeDisplays(rigMonitors.take(1).toList());
        _wait(async);
        expect(told, [_onScreen], reason: 'the overlay only moved');
        rig.overlay.showWorks = false;
        rig.changeDisplays(rigMonitors);
        _wait(async);
        expect(told, [_onScreen, _inApp]);
        rig.overlay.showWorks = true;
        rig.changeDisplays(rigMonitors);
        _wait(async);
        expect(told, [_onScreen, _inApp, _onScreen]);
      });
    },
  );

  test('switching drawing off and on in one share says it again', () {
    _told((async, rig, told) {
      final settings = rig.container.read(
        voiceSettingsControllerProvider.notifier,
      );
      settings.setScreenShareAllowAnnotations(false);
      _wait(async);
      settings.setScreenShareAllowAnnotations(true);
      _wait(async);
      expect(told, [_onScreen, _onScreen]);
    });
  });
}
