// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Watch screen shares automatically" is off by default and "Watch cameras
/// automatically" on; both are persisted and read by the watch controllers.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/mid_flight_capture.dart';
import 'voice_settings_screen_harness.dart';

const _key = 'slimm.voice.auto_watch_shares';
const _cameraKey = 'slimm.voice.auto_watch_cameras';

Finder get _toggle => find.byWidgetPredicate(
  (w) =>
      w is AppToggle && w.semanticLabel == 'Watch screen shares automatically',
);

Finder get _cameraToggle => find.byWidgetPredicate(
  (w) => w is AppToggle && w.semanticLabel == 'Watch cameras automatically',
);

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(
    wrap(const VoiceSettingsBody(), overrides: ungatedSession()),
  );
  await expectSettled(tester, 'voice settings');
  await tester.scrollUntilVisible(
    _toggle,
    200,
    scrollable: find.bySubtype<Scrollable>().first,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the video card offers both, shares off and cameras on', (
    tester,
  ) async {
    await _open(tester);
    expect(tester.widget<AppToggle>(_toggle).value, isFalse);
    expect(find.text('Watch screen shares automatically'), findsOneWidget);
    expect(
      find.text('When off, a share stays hidden until you watch it.'),
      findsOneWidget,
    );
    expect(tester.widget<AppToggle>(_cameraToggle).value, isTrue);
    expect(find.text('Watch cameras automatically'), findsOneWidget);
    expect(
      find.text('When off, a camera stays hidden until you watch it.'),
      findsOneWidget,
    );
  });

  testWidgets('the camera switch sits right under the stream one', (
    tester,
  ) async {
    await _open(tester);
    final shares = tester.getRect(_toggle);
    final cameras = tester.getRect(_cameraToggle);
    expect(cameras.top, greaterThan(shares.bottom - 1));
    expect(cameras.top - shares.bottom, lessThan(80));
  });

  testWidgets('turning shares on persists', (tester) async {
    await _open(tester);
    await tester.tap(_toggle);
    await expectSettled(tester, 'voice settings');
    expect((await SharedPreferences.getInstance()).getBool(_key), isTrue);
  });

  testWidgets('turning cameras off persists', (tester) async {
    await _open(tester);
    await tester.tap(_cameraToggle);
    await expectSettled(tester, 'voice settings');
    expect(
      (await SharedPreferences.getInstance()).getBool(_cameraKey),
      isFalse,
    );
  });

  testWidgets('a stored choice is shown', (tester) async {
    SharedPreferences.setMockInitialValues({_key: true, _cameraKey: false});
    await _open(tester);
    expect(tester.widget<AppToggle>(_toggle).value, isTrue);
    expect(tester.widget<AppToggle>(_cameraToggle).value, isFalse);
  });
}
