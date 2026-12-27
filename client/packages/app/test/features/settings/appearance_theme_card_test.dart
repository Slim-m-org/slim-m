// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Appearance's first card: light, dark or the device's choice, the theme in
/// use, a few others one tap away in an order that holds still, and the ways
/// further.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/display_preferences.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_settings_section.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_segmented_row.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_stage.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

const _forest = ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.forest));

/// The quick row's tiles from left to right.
List<String> _quick(WidgetTester tester) {
  final tiles =
      find
          .byWidgetPredicate((w) => '${w.key}'.contains("quick-"))
          .evaluate()
          .toList()
        ..sort(
          (a, b) => tester
              .getTopLeft(find.byElementPredicate((e) => e == a))
              .dx
              .compareTo(
                tester.getTopLeft(find.byElementPredicate((e) => e == b)).dx,
              ),
        );
  return [
    for (final tile in tiles)
      (tile.widget.key! as ValueKey<String>).value.substring(6),
  ];
}

Future<void> _mode(WidgetTester tester, String label) => tapIn(
  tester,
  find.descendant(
    of: find.byWidgetPredicate(
      (w) => w is SettingsSegmentedRow<ThemeMode> && w.label == 'Mode',
    ),
    matching: find.text(label),
  ),
);

ThemeStage _stage(WidgetTester tester) =>
    tester.widget(find.byKey(AppearanceThemeCard.stageKey));

void main() {
  testWidgets('Light and Dark each bring back their own theme', (tester) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    expect(find.text('by slim-m'), findsOneWidget);
    await _mode(tester, 'Light');
    expect(rig.worn.showing(Brightness.dark).name, 'Light');
    await _mode(tester, 'Dark');
    expect(rig.worn.showing(Brightness.light).name, 'Forest');
  });

  testWidgets('System names both themes, each opening a page of its kind', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    expect(find.byKey(AppearanceThemeCard.darkKey), findsNothing);
    await _mode(tester, 'System');
    expect(find.text('When this device is light'), findsOneWidget);
    expect(find.text('When this device is dark'), findsOneWidget);

    await tapIn(tester, find.byKey(AppearanceThemeCard.darkKey));
    expect(find.text('Dark theme'), findsOneWidget);
    expect(themeTile('builtin:forest'), findsOneWidget);
    expect(themeTile('builtin:light'), findsNothing);
    await tapIn(tester, themeTile('builtin:catppuccin'));
    await tapIn(tester, find.byTooltip('Back to Appearance'));
    expect(
      find.descendant(
        of: find.byKey(AppearanceThemeCard.darkKey),
        matching: find.text('Catppuccin'),
      ),
      findsOneWidget,
    );
  });

  for (final (name, size, count) in [
    ('five on a laptop', laptop, 5),
    ('three on a phone', phone, 3),
  ]) {
    testWidgets('$name: the theme in use first, and a tap moves no tile', (
      tester,
    ) async {
      final rig = ThemesRig();
      await rig.wear(_forest);
      await rig.open(tester, size: size);
      final before = _quick(tester);
      expect(before, hasLength(count));
      expect(before.first, 'builtin:forest');
      await tapIn(tester, byKey('quick-${before.last}'));
      expect(rig.worn.showing(Brightness.dark).source.key, before.last);
      expect(_quick(tester), before);
    });
  }

  testWidgets('Enter on a quick tile wears it and keeps focus there', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    final tile = byKey('quick-official:dusk');
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus!.rect;
      if (tester.getRect(tile).contains(focused.center)) break;
    }
    final node = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(rig.worn.showing(Brightness.dark).name, 'Dusk');
    expect(FocusManager.instance.primaryFocus, node);
  });

  testWidgets('a theme nothing holds says Not saved and can be saved', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(
      ThemeSlot(source: const FileThemeSource(), document: themeDoc('Lilac')),
    );
    await rig.open(tester);
    expect(find.text('NOT SAVED'), findsOneWidget);
    await tapIn(tester, byKey('appearance-save-theme'));
    expect(rig.container.read(myThemesProvider).single.document.name, 'Lilac');
    expect(byKey('appearance-save-theme'), findsNothing);
    expect(find.text('by you'), findsOneWidget);
    expect(find.text('Edit Lilac'), findsOneWidget);
  });

  testWidgets('Make your own starts from the theme in use', (tester) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    await tapIn(tester, find.byKey(AppearanceThemeCard.makeKey));
    expect(find.text('New theme'), findsOneWidget);
    expect(find.text('Forest copy'), findsOneWidget);
    await tapIn(tester, find.byTooltip('Back'));
    expect(find.byKey(AppearanceThemeCard.stageKey), findsOneWidget);
  });

  testWidgets('a followed default says who made it', (tester) async {
    final rig = ThemesRig(
      space: FakeThemeSpace(
        themes: [shared('t1', themeDoc('Pine'))],
        defaultId: 't1',
      ),
    );
    await rig.container
        .read(spaceDefaultSlotProvider.notifier)
        .set(
          ThemeSlot(
            source: const SpaceThemeSource('t1'),
            document: themeDoc('Pine'),
          ),
        );
    await rig.open(tester);
    expect(find.text('Space default, by Ren'), findsOneWidget);
  });

  testWidgets('High contrast takes the picture out of the preview', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    await tapIn(tester, byKey('quick-official:dusk'));
    await decode(tester);
    expect(_stage(tester).picture, isNotNull);
    await rig.container
        .read(highContrastControllerProvider.notifier)
        .select(true);
    await settle(tester);
    expect(_stage(tester).picture, isNull);
  });

  for (final (scale, width) in [(1.0, 360.0), (1.3, 360.0), (1.3, 1280.0)]) {
    testWidgets('nothing overflows at ${width.toInt()} wide and '
        '${(scale * 100).round()} %', (tester) async {
      final rig = ThemesRig();
      await rig.container
          .read(themeSelectionProvider.notifier)
          .setMode(ThemeMode.system);
      await rig.open(tester, size: Size(width, 780), textScale: scale);
      expect(tester.takeException(), isNull);
      for (final key in [
        AppearanceThemeCard.stageKey,
        AppearanceThemeCard.darkKey,
        AppearanceThemeCard.allKey,
        AppearanceThemeCard.makeKey,
        AppearanceSettingsSection.scaleSliderKey,
        AppearanceSettingsSection.moreKey,
      ]) {
        await tester.ensureVisible(find.byKey(key));
        await settle(tester);
        final rect = tester.getRect(find.byKey(key));
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$key');
        expect(rect.right, lessThanOrEqualTo(width), reason: '$key');
      }
      if (width < 600) {
        expect(
          tester.getSize(find.byKey(AppearanceThemeCard.allKey)).height,
          greaterThanOrEqualTo(AppSizes.rowTouch),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
}
