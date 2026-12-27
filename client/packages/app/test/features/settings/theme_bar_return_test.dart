// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The theme bar when its page is opened again or come back to, and what a
/// screen reader and a press find on the page around it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_bar.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'theme_bar_rig.dart';
import 'themes_fake_space.dart';
import 'themes_rig.dart';

const _tile = ThemeBar.keyOf;

/// A theme the Space no longer has, its picture still on this device.
final _gone = ThemeSlot(
  source: const SpaceThemeSource('gone'),
  document: themeDoc('Lilac', picture: treatment),
  picture: const SpacePicture('gone'),
);

/// A rig whose lists have loaded and stay, as under the running app, where
/// nothing builds the bar a second time after it opens.
Future<ThemesRig> _warm(WidgetTester tester) async {
  final rig = ThemesRig();
  rig.container.listen(themeGalleryProvider, (_, _) {});
  await decode(tester);
  return rig;
}

Future<void> _close(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
  expect(themeBar, findsNothing);
}

void main() {
  for (final (where, mode, arrows) in [
    ('in the middle', ThemeMode.dark, ['Earlier themes', 'More themes']),
    ('at System', ThemeMode.system, ['More themes']),
  ]) {
    testWidgets('opened again $where it still has its arrows', (tester) async {
      final rig = await _warm(tester);
      await rig.wear(
        const ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.softDark)),
      );
      await rig.container.read(themeSelectionProvider.notifier).setMode(mode);
      await rig.open(tester);
      for (var i = 0; i < 2; i++) {
        await _close(tester);
        await tester.tap(find.text('open settings'));
        await settle(tester);
        await tester.pump();
        expect([
          for (final arrow in ['Earlier themes', 'More themes'])
            if (find.bySemanticsLabel(arrow).evaluate().isNotEmpty) arrow,
        ], arrows);
      }
    });
  }

  testWidgets('a theme chosen on the All page is in view on the way back', (
    tester,
  ) async {
    final rig = await _warm(tester);
    await rig.open(tester);
    await tester.drag(themeBar, const Offset(-200, 0));
    await settle(tester);
    await tapIn(tester, find.byKey(AppearanceThemeCard.allKey));
    await tapIn(tester, themeTile('official:dusk'));
    await tapIn(tester, find.byTooltip('Back to Appearance'));
    expect(rig.worn.showing(Brightness.dark).name, 'Dusk');
    expectTileInView(tester, _tile('official:dusk'));
  });

  testWidgets('on a phone every control of the page is a button of its own', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final rig = await _warm(tester);
    await rig.open(tester, size: phone);
    final tappable = find.semantics.byAction(SemanticsAction.tap).evaluate();
    for (final node in tappable) {
      expect(node.rect.height, lessThan(160), reason: node.label);
    }
    expect(
      tappable.map((n) => n.label),
      containsAll([
        'System, Light by day, Dark at night',
        'All themes, sharing and importing',
        startsWith('Edit a copy of '),
        'More display options',
      ]),
    );
    semantics.dispose();
  });

  testWidgets('a theme that is not saved stays while the page is open, with '
      'its picture', (tester) async {
    final rig = await _warm(tester);
    await rig.pictures.write('space-gone', forestPicture);
    await rig.wear(_gone);
    await rig.open(tester);
    await chooseTile(tester, _tile('builtin:forest'));
    await reachTile(tester, _tile('space:gone'));
    await chooseTile(tester, _tile('space:gone'));
    expect(rig.worn.showing(Brightness.dark).name, 'Lilac');
    expect(rig.pictures.pictures, contains('space-gone'));
    expect(find.byKey(const Key('appearance-theme-error')), findsNothing);

    await chooseTile(tester, _tile('builtin:forest'));
    await _close(tester);
    await decode(tester);
    expect(rig.pictures.pictures, isEmpty, reason: 'nothing names it now');
  });

  testWidgets('a saved theme leaves no second tile behind', (tester) async {
    final rig = await _warm(tester);
    await rig.pictures.write('space-gone', forestPicture);
    await rig.wear(_gone);
    await rig.open(tester);
    await tapIn(tester, byKey('appearance-save-theme'));
    expect(find.byKey(AppearanceThemeCard.editKey), findsOneWidget);
    expect(
      find.descendant(of: themeBar, matching: find.text('Lilac')),
      findsOneWidget,
    );
  });
}
