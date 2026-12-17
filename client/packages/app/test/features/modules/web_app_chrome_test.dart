// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The web app page under the real appChromeBuilder (decision 0149): a lock, a
/// ringing call or a call-audio question sits above the Navigator, so the
/// native view has to step aside for it, and the rectangle it reports has to
/// be right at every interface scale.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/features/voice/providers/call_audio_ask.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_design_system/design_system.dart' show AppSpinner;
import 'package:slimm_platform/platform.dart' show BiometricAuthChannel;

import 'web_app_harness.dart';

const _ring = api.CallRinging(
  channelId: 'dm-1',
  ringId: 'ring-1',
  callerId: 'caller-1',
);

final _ask = (
  channelId: 'c1',
  session: api.CallAudioState.fromJson(const {
    'module_id': 'transcript',
    'module_name': 'Transcript',
    'purpose': 'Writes down what is said.',
    'keeps': 'The text.',
    'status': 'asking',
    'asked_by': 'asker',
    'included': ['asker'],
    'pending': ['me'],
    'expires_at_ms': 4102444800000,
    'full': false,
  }),
  key: 'c1/transcript/4102444800000',
);

final _signedIn = StreamController<bool>.broadcast();

final _lock = appLockControllerProvider.overrideWith(
  (ref) => AppLockController(
    AppLockHost(
      enabled: () => true,
      signedIn: () => true,
      signedInChanges: _signedIn.stream,
      channel: BiometricAuthChannel.new,
      disable: () async {},
    ),
  ),
);

Future<WebAppRig> _open(
  WidgetTester tester, {
  List<Override> extra = const [],
  double ratio = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  final rig = WebAppRig(chrome: true, extra: [_lock, ...extra]);
  await rig.pump(tester, ratio: ratio);
  await rig.openPage(tester);
  return rig;
}

void main() {
  webAppTest('a locked app hides the view and a unlock shows it again', (
    tester,
  ) async {
    final rig = await _open(tester);
    expect(rig.host.calls.last, 'focus');
    rig.container.read(appLockControllerProvider.notifier).armOnLaunch();
    await settle(tester);
    expect(rig.host.calls.last, 'visible false');
    _signedIn.add(false);
    await settle(tester);
    expect(rig.host.calls.sublist(rig.host.calls.length - 2), [
      'visible true',
      'focus',
    ]);
  });

  webAppTest('a ringing call hides the view until it is answered or gone', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.events.add(_ring);
    await settle(tester);
    expect(rig.host.calls.last, 'visible false');
    rig.events.add(
      const api.CallRingEnded(
        channelId: 'dm-1',
        ringId: 'ring-1',
        outcome: api.CallOutcome.canceled,
      ),
    );
    await settle(tester);
    expect(rig.host.calls.sublist(rig.host.calls.length - 2), [
      'visible true',
      'focus',
    ]);
  });

  webAppTest('a call-audio question hides the view, closing it shows it', (
    tester,
  ) async {
    final pending = StateProvider<CallAudioAsk?>((ref) => null);
    final rig = await _open(
      tester,
      extra: [
        pendingCallAudioAskProvider.overrideWith((ref) => ref.watch(pending)),
      ],
    );
    rig.container.read(pending.notifier).state = _ask;
    await settle(tester);
    expect(rig.host.calls.last, 'visible false');
    rig.container.read(pending.notifier).state = null;
    await settle(tester);
    expect(rig.host.calls.last, 'focus');
  });

  webAppTest('an open title bar menu hides the view until it closes', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.container.read(pageCoversProvider.notifier).state = 1;
    await settle(tester);
    expect(rig.host.calls.last, 'visible false');
    rig.container.read(pageCoversProvider.notifier).state = 0;
    await settle(tester);
    expect(rig.host.calls.last, 'focus');
  });

  webAppTest('a minimised window hides the page until it is back', (
    tester,
  ) async {
    final rig = await _open(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    // No frame: a hidden window may never draw another one.
    await tester.idle();
    expect(rig.host.calls.last, 'visible false');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(rig.host.calls.last, 'focus');
  });

  for (final percent in [80, 100, 130]) {
    webAppTest('at $percent% the rectangle is the page area in window pixels', (
      tester,
    ) async {
      final rig = await _open(tester);
      await tester.runAsync(
        () => rig.container
            .read(uiScaleControllerProvider.notifier)
            .select(percent),
      );
      await settle(tester);
      // The window is 900x700 at ratio 1, whatever the interface scale.
      final rect = rig.host.rects.last;
      expect(rig.host.ratios.last, 1);
      expect(rect.left, closeTo(0, 0.5));
      expect(rect.width, closeTo(900, 0.5));
      expect(rect.bottom, closeTo(700, 0.5));
      final header = tester.getRect(find.text('Low Poly Arena'));
      expect(rect.top, greaterThan(header.bottom - 1));
      expect(rect.top, lessThan(100));
    });
  }

  webAppTest('on a 2x window the ratio sent is the window ratio, not scaled', (
    tester,
  ) async {
    final rig = await _open(tester);
    await tester.runAsync(
      () => rig.container.read(uiScaleControllerProvider.notifier).select(130),
    );
    tester.view.devicePixelRatio = 2;
    await settle(tester);
    expect(rig.host.ratios.last, 2);
    expect(rig.host.rects.last.width, closeTo(450, 0.5));
  });

  webAppTest('a display scale change while open is sent with the new size', (
    tester,
  ) async {
    final rig = await _open(tester);
    tester.view.devicePixelRatio = 1.25;
    await settle(tester);
    expect(rig.host.ratios.last, 1.25);
    expect(rig.host.rects.last.width, closeTo(720, 0.5));
  });

  webAppTest('the loading spinner is gone once the page has loaded', (
    tester,
  ) async {
    final rig = await _open(tester);
    expect(find.bySubtype<AppSpinner>(), findsOneWidget);
    rig.host.emit(WebAppEvent.loaded);
    await settle(tester);
    rig.container.read(pageCoversProvider.notifier).state = 1;
    await settle(tester);
    expect(find.bySubtype<AppSpinner>(), findsNothing);
  });

  webAppTest('opened on a 1.5x window the page fills it', (tester) async {
    final rig = await _open(tester, ratio: 1.5);
    expect(rig.host.ratios.last, 1.5);
    expect(rig.host.rects.last.width, closeTo(600, 0.5));
    expect(rig.host.rects.last.bottom, closeTo(700 / 1.5, 0.5));
  });
}
