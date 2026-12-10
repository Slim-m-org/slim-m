// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking a mention suggestion by touch under a web screen reader leaves the
/// composer a live input connection, so the words typed next land after it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_send_focus.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;

import '../../support/async_wait.dart';
import 'composer_harness.dart';

void main() {
  late TextEditingController controller;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    controller = TextEditingController();
  });

  tearDown(() {
    controller.dispose();
    debugWebFocusCycle = null;
  });

  Future<void> pumpAndPick(WidgetTester tester, {bool byKey = false}) async {
    debugWebFocusCycle = true;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.android,
        extraOverrides: [
          membersProvider.overrideWith(
            (ref) => [
              const api.UserProfile(
                id: 'u1',
                username: 'tester-ben',
                displayName: 'Ben2',
                createdAt: 0,
              ),
            ],
          ),
        ],
      ),
    );
    final field = find.bySubtype<EditableText>();
    await tester.tap(field);
    await tester.pump();
    // A phone keyboard is still composing the word it just typed.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '@tester-b',
        selection: TextSelection.collapsed(offset: 9),
        composing: TextRange(start: 0, end: 9),
      ),
    );
    await tester.pump();
    expect(controller.value.composing, const TextRange(start: 0, end: 9));
    final row = find.descendant(
      of: find.bySubtype<ComposerAutocomplete>(),
      matching: find.text('Ben2'),
    );
    await waitUntil(
      tester,
      () => row.evaluate().isNotEmpty,
      timeout: const Duration(seconds: 3),
    );
    tester.testTextInput.log.clear();
    if (byKey) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    } else {
      await tester.tap(row, kind: PointerDeviceKind.touch);
    }
    await tester.pump();
    await tester.pump();
  }

  testWidgets('the pick reopens the input connection and clears composing', (
    tester,
  ) async {
    await pumpAndPick(tester);
    expect(controller.text, '@tester-ben ');
    expect(controller.value.composing, TextRange.empty);
    final calls = [
      for (final call in tester.testTextInput.log)
        if (call.method == 'TextInput.clearClient' ||
            call.method == 'TextInput.setClient')
          call.method,
    ];
    expect(calls, ['TextInput.clearClient', 'TextInput.setClient']);
    expect(tester.testTextInput.editingState!['text'], '@tester-ben ');
  });

  testWidgets('a keyboard accept keeps the input connection', (tester) async {
    await pumpAndPick(tester, byKey: true);
    expect(controller.text, '@tester-ben ');
    final calls = [for (final call in tester.testTextInput.log) call.method];
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.setClient')));
  });

  testWidgets('words typed after the pick land after the mention', (
    tester,
  ) async {
    await pumpAndPick(tester);
    tester.testTextInput.enterText('@tester-ben after mention');
    await tester.pump();
    expect(controller.text, '@tester-ben after mention');
  });
}
