// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The desktop popover's header is the phone panel's: the Emoji/GIF switch
/// ends the search row instead of stacking above it, on both tabs, at every
/// width the popover can be given (rule 3 and law 1 of
/// `docs/design/desktop-vs-mobile.md`).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_picker_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_picker_switch.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

Future<void> _open(
  WidgetTester tester, {
  ComposerPickerTab tab = ComposerPickerTab.emoji,
  double width = 320,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride(
          (request) async => http.Response(
            jsonEncode({'results': <Object?>[]}),
            200,
            headers: const {'content-type': 'application/json'},
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: ComposerPickerPanel(
              initialTab: tab,
              width: width,
              onSelectEmoji: (_) {},
              onPickedGif: (_) {},
              onClose: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
}

Rect _rect(WidgetTester tester, Finder finder) => tester.getRect(finder);

Finder get _search => find.byWidgetPredicate((w) => w is AppInput);

Future<void> _focusSearch(WidgetTester tester) async {
  await waitUntil(
    tester,
    () => FocusManager.instance.primaryFocus?.context != null,
    reason: 'the search field never took focus',
  );
}

void main() {
  for (final tab in ComposerPickerTab.values) {
    testWidgets('the ${tab.name} tab keeps the switch on the search row', (
      tester,
    ) async {
      await _open(tester, tab: tab);

      final field = _rect(tester, _search);
      final emoji = _rect(tester, find.byKey(ComposerPickerSwitch.emojiKey));
      final gif = _rect(tester, find.byKey(ComposerPickerSwitch.gifKey));
      expect((field.center.dy - gif.center.dy).abs(), lessThan(1));
      expect((emoji.center.dy - gif.center.dy).abs(), lessThan(1));
      expect(field.right, lessThanOrEqualTo(emoji.left));
      expect(
        gif.right,
        lessThanOrEqualTo(320 - AppSpacing.s8 + 0.5),
        reason: 'the switch stays inside the card',
      );
    });
  }

  testWidgets('the header is one row tall, not a stacked pair', (tester) async {
    await _open(tester);

    final field = _rect(tester, _search);
    expect(
      field.top,
      lessThan(AppSizes.controlLg + AppSpacing.s8),
      reason: 'search starts at the top of the card, not under a tab row',
    );
    final switcher = _rect(tester, find.byKey(ComposerPickerSwitch.gifKey));
    expect(switcher.top, greaterThanOrEqualTo(field.top - 4));
    expect(switcher.bottom, lessThanOrEqualTo(field.bottom + 4));
  });

  testWidgets('the switch does not move when the tab changes', (tester) async {
    await _open(tester);
    final onEmoji = _rect(tester, find.byKey(ComposerPickerSwitch.gifKey));

    await tester.tap(find.byKey(ComposerPickerSwitch.gifKey));
    await pumpFrames(tester);

    expect(find.text('Search GIFs'), findsOneWidget);
    final onGifs = _rect(tester, find.byKey(ComposerPickerSwitch.gifKey));
    expect(onGifs.topLeft.dx, closeTo(onEmoji.topLeft.dx, 0.5));
    expect(onGifs.topLeft.dy, closeTo(onEmoji.topLeft.dy, 0.5));
  });

  testWidgets(
    'the search keeps focus on open and the switch sits just before it',
    (tester) async {
      await _open(tester);
      await _focusSearch(tester);

      final focused = FocusManager.instance.primaryFocus!;
      expect(
        focused.rect.overlaps(_rect(tester, _search)),
        isTrue,
        reason: 'the search field is what autofocus picked',
      );

      for (final key in [
        ComposerPickerSwitch.gifKey,
        ComposerPickerSwitch.emojiKey,
      ]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus!.rect.overlaps(
            _rect(tester, find.byKey(key)),
          ),
          isTrue,
          reason: 'Shift+Tab walks back through the switch from the search',
        );
      }
    },
  );

  testWidgets('Enter on a focused segment switches the tab', (tester) async {
    await _open(tester);
    await _focusSearch(tester);

    for (var i = 0; i < 2; i++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);

    expect(find.text('Search GIFs'), findsOneWidget);
  });

  for (final width in [240.0, 280.0]) {
    testWidgets('a $width wide popover lays the header out without overflow', (
      tester,
    ) async {
      for (final tab in ComposerPickerTab.values) {
        await _open(tester, tab: tab, width: width);

        final field = _rect(tester, _search);
        final gif = _rect(tester, find.byKey(ComposerPickerSwitch.gifKey));
        expect(field.width, greaterThan(0));
        expect(field.right, lessThanOrEqualTo(gif.left));
        expect(gif.right, lessThanOrEqualTo(width));
        expect(tester.takeException(), isNull);
      }
    });
  }
}
