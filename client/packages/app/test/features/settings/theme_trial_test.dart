// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// See it in the app: the whole app wears a theme under a bar, can be scrolled
/// and not pressed, and every way out but Use theme brings the old one back.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_trial.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_rig.dart';

const _forest = ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.forest));

/// The page open with Forest worn, then the trial, one theme further.
Future<ThemesRig> _trying(
  WidgetTester tester, {
  Size size = laptop,
  double textScale = 1,
  bool scrolled = true,
}) async {
  final rig = ThemesRig();
  await rig.wear(_forest);
  await rig.open(tester, page: 'themes', size: size, textScale: textScale);
  if (scrolled) await reveal(tester, themeTile('builtin:forest'));
  await tapIn(tester, byKey('theme-try'));
  return rig;
}

String? _tried(ThemesRig rig) =>
    rig.container.read(themeTrialProvider)?.current.name;

void _expectBack(ThemesRig rig, String way) {
  expect(byKey('theme-trial-bar'), findsNothing, reason: way);
  expect(rig.worn.showing(Brightness.light).name, 'Forest', reason: way);
  expect(themeTile('builtin:forest'), findsOneWidget, reason: way);
}

void main() {
  testWidgets('it starts on the theme in use, steps by button and arrow, and '
      'paints the app', (tester) async {
    final rig = await _trying(tester);
    expect(_tried(rig), 'Forest');
    await tapIn(tester, byKey('theme-trial-previous'));
    expect(_tried(rig), 'Catppuccin');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(_tried(rig), 'Dusk', reason: 'it goes round');
    final shown = Theme.of(tester.element(byKey('app-behind')));
    expect(
      shown.extension<AppTokens>()!.surfaceBase,
      rig.container.read(themeTrialProvider)!.current.tokens.surfaceBase,
    );
    expect(rig.selection.dark.name, 'Forest', reason: 'nothing is kept yet');
  });

  testWidgets('Use theme keeps it and goes back to the page', (tester) async {
    final rig = await _trying(tester);
    await tapIn(tester, byKey('theme-trial-previous'));
    await tapIn(tester, byKey('theme-trial-use'));
    expect(byKey('theme-trial-bar'), findsNothing);
    expect(rig.selection.dark.name, 'Catppuccin');
    expect(themeTile('builtin:catppuccin'), findsOneWidget);
  });

  testWidgets('Enter uses the theme: focus starts there', (tester) async {
    final rig = await _trying(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(rig.selection.dark.name, 'Catppuccin');
  });

  final ways = <String, Future<void> Function(WidgetTester, ThemesRig)>{
    'Cancel': (tester, _) => tapIn(tester, byKey('theme-trial-cancel')),
    'Escape': (tester, _) =>
        tester.sendKeyEvent(LogicalKeyboardKey.escape).then((_) {}),
    'system back': (tester, _) async => tester.binding.handlePopRoute(),
    'a swipe from the left edge': (tester, _) =>
        tester.dragFrom(const Offset(4, 300), const Offset(200, 0)),
    'an answered call': (tester, rig) async =>
        rig.container.read(rig.inCall.notifier).state = true,
  };
  for (final MapEntry(key: way, value: leave) in ways.entries) {
    testWidgets('$way brings the old theme and the page back where it was', (
      tester,
    ) async {
      final rig = await _trying(tester, size: phone);
      final list = find
          .descendant(
            of: find.byKey(const Key('themes-page-list'), skipOffstage: false),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
              skipOffstage: false,
            ),
            skipOffstage: false,
          )
          .first;
      final position = tester.state<ScrollableState>(list).position;
      final before = position.pixels;
      expect(before, greaterThan(0));
      await tapIn(tester, byKey('theme-trial-next'));
      await leave(tester, rig);
      await settle(tester);
      _expectBack(rig, way);
      expect(position.pixels, before);
    });
  }

  testWidgets('the app scrolls and cannot be pressed', (tester) async {
    final rig = await _trying(tester);
    final message = find.text('message 4');
    final before = tester.getTopLeft(message).dy;
    await tester.tap(message, warnIfMissed: false);
    await tester.longPress(message, warnIfMissed: false);
    await settle(tester);
    expect(rig.pressed, 0);
    await tester.drag(byKey('app-behind'), const Offset(0, -120));
    await settle(tester);
    expect(tester.getTopLeft(message).dy, lessThan(before - 80));
  });

  testWidgets('Tab stays in the bar, and the way back lands on the theme in '
      'use', (tester) async {
    final rig = await _trying(tester);
    for (var i = 0; i < 9; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final at = FocusManager.instance.primaryFocus!.context!;
      expect(
        at.findAncestorWidgetOfExactType<FocusScope>(),
        isNotNull,
        reason: 'press $i',
      );
      expect(
        tester
            .getRect(byKey('theme-trial-bar'))
            .contains(
              tester.getCenter(find.byElementPredicate((e) => e == at)),
            ),
        isTrue,
        reason: 'press $i',
      );
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    _expectBack(rig, 'Escape');
    final node = FocusManager.instance.primaryFocus!;
    expect(
      tester.getRect(themeTile('builtin:forest')).overlaps(node.rect),
      isTrue,
    );
  });

  testWidgets('a slot page steps within its kind', (tester) async {
    final rig = ThemesRig();
    await rig.container
        .read(themeSelectionProvider.notifier)
        .setMode(ThemeMode.system);
    await rig.open(tester);
    await tapIn(tester, byKey('appearance-light-theme'));
    expect(find.text('Light theme'), findsOneWidget);
    await tapIn(tester, byKey('theme-try'));
    expect(_tried(rig), 'Light');
    await tapIn(tester, byKey('theme-trial-next'));
    expect(_tried(rig), 'Linen');
    await tapIn(tester, byKey('theme-trial-next'));
    expect(_tried(rig), 'Light');
  });

  for (final (name, size, scale) in [
    ('a laptop', laptop, 1.0),
    ('a 360 px phone at 130 %', const Size(360, 740), 1.3),
  ]) {
    testWidgets('on $name the bar sits under the app, not over it', (
      tester,
    ) async {
      await _trying(tester, size: size, textScale: scale, scrolled: scale == 1);
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(byKey('theme-trial-bar'));
      expect(bar.bottom, size.height);
      expect(bar.width, size.width);
      expect(tester.getRect(byKey('app-behind')).bottom, bar.top);
      final use = tester.getRect(byKey('theme-trial-use'));
      final cancel = tester.getRect(byKey('theme-trial-cancel'));
      expect(use.right, lessThanOrEqualTo(size.width - 12));
      expect(
        use.right - tester.getRect(byKey('theme-trial-previous')).left,
        lessThanOrEqualTo(520),
      );
      if (size.width < 600) {
        expect(use.height, greaterThanOrEqualTo(44));
        expect(cancel.width, closeTo(use.width, 1));
      } else {
        expect(bar.height, inInclusiveRange(56, 72));
      }
    });
  }
}
