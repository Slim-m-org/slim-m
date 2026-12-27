// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Appearance's first card: the theme in use, the pencil beside its name and
/// the bar with every theme, System, Light and Dark first.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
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
import 'package:slimm_app/src/features/settings/widgets/theme_bar.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_stage.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'theme_bar_rig.dart';
import 'themes_fake_space.dart';
import 'themes_rig.dart';

const _forest = ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.forest));
const _halloween = ThemeSlot(
  source: BuiltInThemeSource(AppThemeChoice.halloween),
);
final _linen = ThemeSlot(
  source: const OfficialThemeSource('linen'),
  document: ShippedThemes.linen,
);

const _tile = ThemeBar.keyOf;
final _edit = find.byKey(AppearanceThemeCard.editKey);

ThemeStage _stage(WidgetTester tester) =>
    tester.widget(find.byKey(AppearanceThemeCard.stageKey));

void main() {
  testWidgets('the bar holds every theme there is to choose, in one order', (
    tester,
  ) async {
    final rig = ThemesRig(
      space: FakeThemeSpace(
        themes: [
          shared('t1', themeDoc('Pine')),
          sharedFile('t2', 'Faint', failingDocument().toJson()),
        ],
      ),
    );
    await rig.wear(_forest);
    await rig.container.read(myThemesProvider.notifier).save(themeDoc('Moss'));
    await rig.open(tester);
    final names = <String>{};
    final at = barPosition(tester)..jumpTo(0);
    while (true) {
      await tester.pump();
      final shown =
          find
              .descendant(
                of: themeBar,
                matching: find.byWidgetPredicate(
                  (w) => w is Text && w.data != null,
                ),
              )
              .evaluate()
              .toList()
            ..sort((a, b) {
              double left(Element e) =>
                  (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dx;
              return left(a).compareTo(left(b));
            });
      names.addAll([for (final e in shown) (e.widget as Text).data!]);
      if (at.extentAfter == 0) break;
      at.jumpTo((at.pixels + 100).clamp(0, at.maxScrollExtent));
    }
    expect(names, [
      'System',
      'Light',
      'Dark',
      'Dusk',
      'Linen',
      'Soft dark',
      'True black',
      'Catppuccin',
      'Forest',
      'Moss',
      'Pine',
    ]);
  });

  for (final (name, size) in [('a laptop', laptop), ('a phone', phone)]) {
    testWidgets('on $name it opens at the theme in use, and a tap wears '
        'another without moving it', (tester) async {
      final rig = ThemesRig();
      await rig.wear(_forest);
      await rig.open(tester, size: size);
      expectTileInView(tester, _tile('builtin:forest'));
      expect(tileMarked(tester, _tile('builtin:forest')), isTrue);

      final other = find.byKey(_tile('builtin:catppuccin'));
      final before = tester.getRect(other);
      await tester.tap(other);
      await settle(tester);
      expect(rig.worn.showing(Brightness.light).name, 'Catppuccin');
      expect(tileMarked(tester, _tile('builtin:catppuccin')), isTrue);
      expect(tileMarked(tester, _tile('builtin:forest')), isFalse);
      expect(tester.getRect(other), before);
    });
  }

  testWidgets('System goes between the two chosen last and says which; any '
      'other tile ends that', (tester) async {
    final rig = ThemesRig();
    await rig.wear(_linen);
    await rig.wear(_forest);
    await rig.open(tester);
    await chooseTile(tester, ThemeBar.systemKey);
    expect(rig.selection.mode, ThemeMode.system);
    expect(
      find.text('Your last light and dark theme: Linen, Forest'),
      findsOneWidget,
    );
    expect(tileMarked(tester, ThemeBar.systemKey), isTrue);

    await chooseTile(tester, _tile('builtin:catppuccin'));
    expect(rig.selection.mode, ThemeMode.dark);
    expect(rig.selection.light.name, 'Linen');
    expect(find.text('by slim-m'), findsOneWidget);
  });

  testWidgets('whoever follows the system opens to exactly their pair', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_linen);
    await rig.wear(_forest);
    await rig.container
        .read(themeSelectionProvider.notifier)
        .setMode(ThemeMode.system);
    final before = rig.selection.toJsonText();
    await rig.open(tester);
    expectTileInView(tester, ThemeBar.systemKey);
    expect(
      find.text('Your last light and dark theme: Linen, Forest'),
      findsOneWidget,
    );
    expect(rig.selection.toJsonText(), before);
  });

  testWidgets('Halloween stays in the bar of whoever wore it, also when the '
      'page is opened again', (tester) async {
    final rig = ThemesRig();
    await rig.wear(_halloween);
    await rig.open(tester);
    expectTileInView(tester, _tile('builtin:halloween'));
    await chooseTile(tester, _tile('builtin:dark'));
    expect(rig.worn.showing(Brightness.dark).name, 'Dark');
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.tap(find.text('open settings'));
    await settle(tester);
    await chooseTile(tester, _tile('builtin:halloween'));
    expect(rig.worn.showing(Brightness.dark).name, 'Halloween');
  });

  testWidgets('a button beside the pencil opens the page with all of them', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.open(tester);
    const says = 'All themes, sharing and importing';
    expect(find.byTooltip(says), findsOneWidget);
    expect(find.bySemanticsLabel(says), findsOneWidget);
    await tapIn(tester, find.byKey(AppearanceThemeCard.allKey));
    expect(byKey('theme-open-file'), findsOneWidget);
    expect(byKey('theme-new'), findsOneWidget);
  });

  testWidgets('a mouse moves the bar with its arrows, gone at either end', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.container
        .read(themeSelectionProvider.notifier)
        .setMode(ThemeMode.system);
    await rig.open(tester);
    final more = find.bySemanticsLabel('More themes');
    final earlier = find.bySemanticsLabel('Earlier themes');
    expect(earlier, findsNothing);
    for (var i = 0; i < 9 && more.evaluate().isNotEmpty; i++) {
      await tester.tap(more);
      await settle(tester);
    }
    expectTileInView(tester, _tile('builtin:forest'));
    expect(earlier, findsOneWidget);

    await tester.drag(
      themeBar,
      const Offset(600, 0),
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(more, findsOneWidget);
    expect(rig.selection.mode, ThemeMode.system, reason: 'a drag is no press');
  });

  testWidgets('Enter on a tile wears it and keeps focus there', (tester) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    final tile = find.byKey(_tile('builtin:catppuccin'));
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
      final focused = FocusManager.instance.primaryFocus!.rect;
      if (tile.evaluate().isNotEmpty &&
          tester.getRect(tile).contains(focused.center)) {
        break;
      }
    }
    final node = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(rig.worn.showing(Brightness.dark).name, 'Catppuccin');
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
    expectTileInView(
      tester,
      _tile(rig.worn.showing(Brightness.dark).source.key),
    );
  });

  testWidgets('the pencil copies a slim-m theme and edits an own one', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    expect(find.byTooltip('Edit a copy of Forest'), findsOneWidget);
    await tapIn(tester, _edit);
    expect(find.text('New theme'), findsOneWidget);
    await tapIn(tester, byKey('theme-editor-save'));
    expect(rig.worn.showing(Brightness.dark).name, 'Forest copy');
    expect(find.byTooltip('Edit Forest copy'), findsOneWidget);
    await tapIn(tester, _edit);
    expect(find.text('Edit theme'), findsOneWidget);
  });

  testWidgets('a copy made while System decides takes the place of the one on '
      'screen', (tester) async {
    final rig = ThemesRig();
    await rig.container
        .read(themeSelectionProvider.notifier)
        .setMode(ThemeMode.system);
    await rig.open(tester);
    await tapIn(tester, _edit);
    await tapIn(tester, byKey('theme-editor-save'));
    expect(rig.selection.mode, ThemeMode.system);
    expect(
      [
        rig.selection.light.name,
        rig.selection.dark.name,
      ].where((n) => n.endsWith(' copy')),
      hasLength(1),
    );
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
    expectTileInView(tester, _tile('space:t1'));
  });

  testWidgets('High contrast takes the picture out of the preview', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.wear(_forest);
    await rig.open(tester);
    await chooseTile(tester, _tile('official:dusk'));
    await decode(tester);
    expect(_stage(tester).picture, isNotNull);
    await rig.container
        .read(highContrastControllerProvider.notifier)
        .select(true);
    await settle(tester);
    expect(_stage(tester).picture, isNull);
  });

  for (final (scale, width) in [
    (1.0, 320.0),
    (1.3, 320.0),
    (1.3, 360.0),
    (1.3, 1280.0),
  ]) {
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
        AppearanceThemeCard.allKey,
        AppearanceThemeCard.editKey,
        ThemeBar.systemKey,
        AppearanceSettingsSection.scaleSliderKey,
        AppearanceSettingsSection.moreKey,
      ]) {
        await tester.ensureVisible(find.byKey(key));
        await settle(tester);
        final rect = tester.getRect(find.byKey(key));
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$key');
        expect(rect.right, lessThanOrEqualTo(width), reason: '$key');
      }
      await reachTile(tester, _tile('builtin:forest'));
      expectTileInView(tester, _tile('builtin:forest'));
      if (width < 600) {
        for (final key in [
          AppearanceThemeCard.allKey,
          AppearanceThemeCard.editKey,
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(size.height, greaterThanOrEqualTo(AppSizes.rowTouch));
          expect(size.width, greaterThanOrEqualTo(AppSizes.rowTouch));
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
}
