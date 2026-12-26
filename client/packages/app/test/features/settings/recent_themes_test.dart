// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The last five themes worn here, as they are kept: a Space theme with its
/// file, a theme from a file never.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/settings/providers/recent_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_design_system/design_system.dart';

ThemeDocument _doc(String name, {ThemePicture? picture}) => ThemeDocument.of(
  AppTokens.forest,
  name: name,
  author: 'Ren',
  base: 'forest',
  brightness: Brightness.dark,
  picture: picture,
);

ProviderContainer _container() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

List<String> _keys(List<RecentTheme> recent) => [
  for (final r in recent) r.source.key,
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a Space entry keeps its file but not the picture data', () async {
    final container = _container();
    final picture = ThemePicture(
      dim: 0.4,
      vignette: true,
      blur: 0.2,
      data: Uint8List.fromList([1, 2, 3]),
    );
    await container
        .read(recentThemesProvider.notifier)
        .record(
          ThemeSlot(
            source: const SpaceThemeSource('t1'),
            document: _doc('Pine', picture: picture),
          ),
        );
    await container
        .read(recentThemesProvider.notifier)
        .record(
          ThemeSlot(
            source: const MineThemeSource('m1'),
            document: _doc('Moss'),
          ),
        );

    final recent = container.read(recentThemesProvider);
    expect(recent.first.theme, isNull, reason: 'Mine keeps no copy');
    final space = recent.last.theme!;
    expect(space.name, 'Pine');
    expect(space.picture!.data, isNull);
    expect(space.picture!.dim, 0.4);

    final restarted = _container();
    await restarted.read(recentThemesProvider.notifier).restore();
    final restored = restarted.read(recentThemesProvider);
    expect(_keys(restored), ['mine:m1', 'space:t1']);
    expect(restored.last.theme!.name, 'Pine');
  });

  test('a stored list with junk in it keeps what it can read', () async {
    SharedPreferences.setMockInitialValues({
      recentThemesKey:
          '[{"source":"builtin:dark"},{"source":"file"},{"source":"nope"},'
          '{"source":"space:t1"},{"source":"builtin:dark"},7]',
    });
    final container = _container();
    await container.read(recentThemesProvider.notifier).restore();

    expect(_keys(container.read(recentThemesProvider)), ['builtin:dark']);
  });
}
