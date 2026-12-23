// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking a mention in the canvas comment field reattaches the input on the
/// web under a screen reader for a tap, and leaves it alone for a key.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/widgets/canvas_comment_field.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_send_focus.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

void main() {
  late TextEditingController controller;

  setUp(() => controller = TextEditingController());
  tearDown(() {
    controller.dispose();
    debugWebFocusCycle = null;
  });

  Future<List<String>> pickAndLog(
    WidgetTester tester, {
    required bool byKey,
  }) async {
    debugWebFocusCycle = true;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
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
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: CanvasCommentField(
                controller: controller,
                channelId: 'c1',
                placeholder: 'Comment',
                busy: false,
                onSubmit: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('canvas-comment-field')));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '@tester-b',
        selection: TextSelection.collapsed(offset: 9),
      ),
    );
    await tester.pump();
    final row = find.text('Ben2');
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
    expect(controller.text, '@tester-ben ');
    return [for (final call in tester.testTextInput.log) call.method];
  }

  testWidgets('a tap pick reopens the input connection', (tester) async {
    final calls = await pickAndLog(tester, byKey: false);
    expect(
      calls.where(
        (m) => m == 'TextInput.clearClient' || m == 'TextInput.setClient',
      ),
      ['TextInput.clearClient', 'TextInput.setClient'],
    );
  });

  testWidgets('a key accept keeps the input connection', (tester) async {
    final calls = await pickAndLog(tester, byKey: true);
    expect(calls, isNot(contains('TextInput.clearClient')));
  });

  testWidgets(
    'on a short window with the keyboard up the list stays on screen',
    (tester) async {
      tester.view.physicalSize = const Size(360, 500);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            membersProvider.overrideWith(
              (ref) => [
                for (var i = 0; i < 12; i++)
                  api.UserProfile(
                    id: 'u$i',
                    username: 'tester-$i',
                    displayName: 'Tester $i',
                    createdAt: 0,
                  ),
              ],
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: CanvasCommentField(
                  controller: controller,
                  channelId: 'c1',
                  placeholder: 'Comment',
                  busy: false,
                  onSubmit: () {},
                ),
              ),
            ),
          ),
        ),
      );
      final field = find.byKey(const ValueKey('canvas-comment-field'));
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '@tester',
          selection: TextSelection.collapsed(offset: 7),
        ),
      );
      await tester.pump();
      final list = find.byKey(const ValueKey('canvas-comment-suggestions'));
      await tester.pump();
      await tester.pump();
      final rect = tester.getRect(list);
      expect(
        rect.top,
        greaterThanOrEqualTo(56),
        reason: 'clear of the top bar',
      );
      expect(rect.bottom, lessThanOrEqualTo(tester.getRect(field).top));
      expect(rect.height, greaterThan(AppSizes.controlMd * 2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Enter while an input method is composing posts nothing', (
    tester,
  ) async {
    var posted = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [membersProvider.overrideWith((ref) => [])],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: CanvasCommentField(
              controller: controller,
              channelId: 'c1',
              onSubmit: () => posted++,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('canvas-comment-field')));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(posted, 0);
  });
}
