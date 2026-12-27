// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One light and one dark theme with a mode over them, the Space default while
/// somebody follows it, and how a theme keeps its place through edits, removals
/// and restarts.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'themes_fake_space.dart';

const _forest = ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.forest));

final _pine = ThemeSlot(
  source: const SpaceThemeSource('t1'),
  document: themeDoc('Pine', picture: treatment),
  picture: const SpacePicture('t1'),
);

final _linen = ThemeSlot(
  source: const OfficialThemeSource('linen'),
  document: ShippedThemes.linen,
);

ProviderContainer _container() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

extension on ProviderContainer {
  ThemeSelectionController get chooser => read(themeSelectionProvider.notifier);
  ThemeSelection get chosen => read(themeSelectionProvider);
  WornTheme get worn => read(wornThemeProvider);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a pick is worn at once and leaves the other kind alone', () async {
    final c = _container();
    for (final mode in ThemeMode.values) {
      await c.chooser.setMode(mode);
      await c.chooser.pick(_linen);
      expect(c.chosen.mode, ThemeMode.light, reason: '$mode');
      expect(c.worn.showing(Brightness.dark).name, 'Linen');
      await c.chooser.setMode(mode);
      await c.chooser.pick(_forest);
      expect(c.chosen.mode, ThemeMode.dark, reason: '$mode');
      expect(c.chosen.light.name, 'Linen');
    }
  });

  test(
    'System goes between the light and the dark theme chosen last',
    () async {
      final c = _container();
      await c.chooser.pick(_linen);
      await c.chooser.pick(_forest);
      await c.chooser.setMode(ThemeMode.system);
      expect(c.worn.showing(Brightness.light).name, 'Linen');
      expect(c.worn.showing(Brightness.dark).name, 'Forest');
    },
  );

  test('a pick that keeps System only takes the place of its kind', () async {
    final c = _container();
    await c.chooser.setMode(ThemeMode.system);
    await c.chooser.pick(_forest, keepsSystem: true);
    expect(c.chosen.mode, ThemeMode.system);
    expect(c.worn.showing(Brightness.light).name, 'Light');
    expect(c.worn.showing(Brightness.dark).name, 'Forest');
  });

  test(
    'the Space default is worn while followed, whatever the device',
    () async {
      final c = _container();
      await c.read(spaceDefaultSlotProvider.notifier).set(_pine);
      expect(c.worn.followed, _pine);
      expect(c.worn.showing(Brightness.light).name, 'Pine');

      await c.chooser.setMode(ThemeMode.light);
      expect(c.worn.followed, isNull);
      await c.chooser.follow();
      expect(c.worn.showing(Brightness.light).name, 'Pine');
    },
  );

  test('following a Space with no default wears the own themes', () {
    final c = _container();
    expect(c.chosen.following, isTrue);
    expect(c.worn.followed, isNull);
    expect(c.worn.mode, ThemeMode.system);
  });

  test('themes, pictures and mode survive a restart', () async {
    final c = _container();
    await c.chooser.pick(_linen);
    await c.chooser.pick(_pine);
    await c.chooser.setMode(ThemeMode.system);

    final again = _container();
    await again.chooser.restore();
    expect(again.chosen.toJsonText(), c.chosen.toJsonText());
    final dark = again.chosen.dark;
    expect(dark.source, const SpaceThemeSource('t1'));
    expect(dark.picture, const SpacePicture('t1'));
    expect(dark.treatment!.dim, treatment.dim);
  });

  test('a slot this version cannot read goes plain, the rest stays', () async {
    SharedPreferences.setMockInitialValues({
      themeSelectionKey:
          '{"mode":"system","following":false,'
          '"light":{"source":"official:linen","theme":${ShippedThemes.linen.toJsonText()}},'
          '"dark":{"source":"later:thing"}}',
    });
    final c = _container();
    await c.chooser.restore();
    expect(c.chosen.light.name, 'Linen');
    expect(c.chosen.dark.name, 'Dark');
  });

  test('unreadable storage falls back to Light and Dark', () async {
    SharedPreferences.setMockInitialValues({themeSelectionKey: 'not json'});
    final c = _container();
    await c.chooser.restore();
    expect(c.chosen.mode, ThemeMode.system);
    expect((c.chosen.light.name, c.chosen.dark.name), ('Light', 'Dark'));
  });

  test('an own theme turned light moves over and stays worn', () async {
    final c = _container();
    const source = MineThemeSource('m1');
    await c.chooser.pick(ThemeSlot(source: source, document: themeDoc('Moss')));
    final light = themeDoc('Moss', base: 'light');
    await c.chooser.refresh(source, ThemeSlot(source: source, document: light));
    expect(c.chosen.light.source, source);
    expect(c.chosen.dark.name, 'Dark');
    expect(c.worn.showing(Brightness.dark).source, source);
  });

  test('every source reads back from its key', () {
    const sources = <ThemeSource>[
      BuiltInThemeSource(AppThemeChoice.forest),
      OfficialThemeSource('dusk'),
      MineThemeSource('m1'),
      SpaceThemeSource('t1'),
      FileThemeSource(),
    ];
    for (final source in sources) {
      expect(ThemeSource.parse(source.key), source, reason: source.key);
    }
    for (final unknown in ['builtin:neon', 'mine:', 'shared:t1', 'files']) {
      expect(ThemeSource.parse(unknown), isNull, reason: unknown);
    }
  });
}
