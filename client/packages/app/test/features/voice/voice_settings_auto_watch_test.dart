// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Watch screen shares automatically": on by default, persisted, and read by
/// the share-watch controller to decide whether a new share starts watched.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/mid_flight_capture.dart';
import 'voice_settings_screen_harness.dart';

const _key = 'slimm.voice.auto_watch_shares';

Finder get _toggle => find.byWidgetPredicate(
  (w) =>
      w is AppToggle && w.semanticLabel == 'Watch screen shares automatically',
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

  testWidgets('the video card offers it, on, with its note', (tester) async {
    await _open(tester);
    expect(tester.widget<AppToggle>(_toggle).value, isTrue);
    expect(find.text('Watch screen shares automatically'), findsOneWidget);
    expect(
      find.text('When off, a share stays hidden until you watch it.'),
      findsOneWidget,
    );
  });

  testWidgets('turning it off persists', (tester) async {
    await _open(tester);
    await tester.tap(_toggle);
    await expectSettled(tester, 'voice settings');
    expect((await SharedPreferences.getInstance()).getBool(_key), isFalse);
  });

  testWidgets('a stored off shows off', (tester) async {
    SharedPreferences.setMockInitialValues({_key: false});
    await _open(tester);
    expect(tester.widget<AppToggle>(_toggle).value, isFalse);
  });
}
