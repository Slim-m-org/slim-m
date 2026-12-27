// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Wearing a theme keeps it: a Space theme that is removed stays with whoever
/// uses it, picture and all, and a picture nobody names any more is let go.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/recent_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_pictures.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store_sync.dart';
import 'package:slimm_app/src/providers/providers.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

final _pine = themeDoc('Pine', author: 'Ren', picture: treatment);

ThemesRig _rig({
  List<Map<String, dynamic>>? themes,
  String? defaultId,
  Map<String, Object> stored = const {},
}) {
  final rig = ThemesRig(
    space: FakeThemeSpace(
      themes: themes ?? [shared('t1', _pine)],
      defaultId: defaultId,
    ),
    stored: stored,
  );
  addTearDown(rig.container.dispose);
  rig.container.listen(themeGalleryProvider, (_, _) {});
  return rig;
}

Future<ThemeGallery> _loaded(ThemesRig rig) async {
  await rig.container.read(spaceThemesProvider.future);
  await pumpEventQueue();
  return rig.container.read(themeGalleryProvider);
}

Future<ThemeSlot> _slotOf(ThemesRig rig, String name) async =>
    (await _loaded(rig)).all.firstWhere((e) => e.name == name).slot!;

List<String> _recent(ThemesRig rig) => [
  for (final r in rig.container.read(recentThemesProvider)) r.source.key,
];

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

void main() {
  test(
    'a removed Space theme stays with whoever uses it, picture too',
    () async {
      final rig = _rig();
      await wearTheme(rig.container, await _slotOf(rig, 'Pine'));
      expect(rig.pictures.pictures['space-t1'], forestPicture);

      rig.space.themes.clear();
      rig.container.invalidate(spaceThemesProvider);
      final gallery = await _loaded(rig);
      expect(gallery.space, isEmpty);
      expect(gallery.unsaved.single.name, 'Pine');
      expect(rig.worn.showing(Brightness.dark).name, 'Pine');

      final picture = themePictureProvider(const SpacePicture('t1'));
      rig.container.listen(picture, (_, _) {});
      rig.space.calls.clear();
      expect(await rig.container.read(picture.future), isNotNull);
      expect(rig.space.calls, isEmpty, reason: 'it reads its own copy');
    },
  );

  test(
    'Save on it keeps an own theme with the picture, worn from there',
    () async {
      final rig = _rig();
      final slot = await _slotOf(rig, 'Pine');
      await wearTheme(rig.container, slot);
      rig.space.themes.clear();

      await ThemeGalleryActions(rig.container).keep(slot);

      final own = rig.container.read(myThemesProvider).single;
      expect(own.document.name, 'Pine');
      expect(rig.selection.dark.source, MineThemeSource(own.id));
      expect(rig.pictures.pictures.keys, [own.picture]);
      expect(rig.pictures.pictures[own.picture], forestPicture);
    },
  );

  test('leaving a Space theme lets its picture go', () async {
    final rig = _rig();
    await wearTheme(rig.container, await _slotOf(rig, 'Pine'));
    await wearTheme(
      rig.container,
      const ThemeSlot(source: BuiltInThemeSource(AppThemeChoice.forest)),
    );
    expect(rig.pictures.pictures, isEmpty);
  });

  test('a picture the other theme still shows stays', () async {
    final rig = _rig();
    final pine = await _slotOf(rig, 'Pine');
    await wearTheme(rig.container, pine);
    await rig.container.read(themeSelectionProvider.notifier).follow();
    await wearTheme(rig.container, const ThemeSlot.plainLight());
    expect(rig.pictures.pictures.keys, ['space-t1']);
  });

  test('the last five worn come first, the theme left behind next', () async {
    final rig = _rig();
    for (final choice in [
      AppThemeChoice.dark,
      AppThemeChoice.forest,
      AppThemeChoice.softDark,
      AppThemeChoice.trueBlack,
      AppThemeChoice.catppuccin,
      AppThemeChoice.forest,
    ]) {
      await wearTheme(
        rig.container,
        ThemeSlot(source: BuiltInThemeSource(choice)),
      );
    }
    expect(_recent(rig), [
      'builtin:forest',
      'builtin:catppuccin',
      'builtin:trueBlack',
      'builtin:softDark',
      'builtin:dark',
    ]);
  });

  test('a changed default reaches a follower with its picture', () async {
    final rig = _rig(defaultId: 't1');
    rig.container.read(sessionProvider).set(_tokens);
    rig.container.listen(spaceThemeSyncProvider, (_, _) {});
    await _loaded(rig);
    await pumpEventQueue();
    expect(rig.worn.followed!.name, 'Pine');
    expect(rig.pictures.pictures.keys, ['space-t1']);

    rig.space.defaultId = null;
    rig.container.invalidate(spaceThemesProvider);
    await _loaded(rig);
    await pumpEventQueue();
    expect(rig.worn.followed, isNull);
    expect(rig.pictures.pictures, isEmpty);
  });

  test('a server without shared themes changes nothing', () async {
    final rig = _rig()..space.listFails = true;
    await rig.container
        .read(spaceDefaultSlotProvider.notifier)
        .set(ThemeSlot(source: const SpaceThemeSource('t1'), document: _pine));
    rig.container.read(sessionProvider).set(_tokens);
    rig.container.listen(spaceThemeSyncProvider, (_, _) {});
    await pumpEventQueue();
    expect(rig.worn.followed!.name, 'Pine', reason: 'offline it stays');
    final gallery = rig.container.read(themeGalleryProvider);
    expect(gallery.plain, hasLength(6));
    expect(gallery.official.map((e) => e.name), ['Dusk', 'Linen']);
  });
}
