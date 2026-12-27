// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The groups of the Themes page: what is in each, which one is worn, why a
/// shared theme cannot be used, and a shipped theme's copy in the Space shown
/// on its own tile only.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/official_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

Future<ThemeGallery> _gallery(ThemesRig rig) async {
  addTearDown(rig.container.dispose);
  rig.container.listen(themeGalleryProvider, (_, _) {});
  await rig.container.read(officialThemesProvider.future);
  await rig.container
      .read(spaceThemesProvider.future)
      .then<void>((_) {}, onError: (_) {});
  await pumpEventQueue();
  return rig.container.read(themeGalleryProvider);
}

ThemesRig _rig(List<Map<String, dynamic>> themes, {String? defaultId}) =>
    ThemesRig(
      space: FakeThemeSpace(themes: themes, defaultId: defaultId),
    );

void main() {
  test('slim-m first in the order it ships, then the six plain ones', () async {
    final gallery = await _gallery(_rig([shared('t1', themeDoc('Pine'))]));
    expect(gallery.all.map((e) => e.name), [
      'Dusk',
      'Linen',
      'Light',
      'Dark',
      'Soft dark',
      'True black',
      'Catppuccin',
      'Forest',
      'Pine',
    ]);
    expect(gallery.official.first.slot!.picture, const OfficialPicture('dusk'));
    expect(gallery.official.first.credit!.text, contains('A Photographer'));
    expect(gallery.official.last.credit, isNull);
  });

  test('Halloween is offered only to whoever ever wore it', () async {
    final rig = _rig([]);
    List<String> plain(ThemeGallery gallery) => [
      for (final e in gallery.plain) e.name,
    ];
    expect(plain(await _gallery(rig)), isNot(contains('Halloween')));
    const halloween = ThemeSlot(
      source: BuiltInThemeSource(AppThemeChoice.halloween),
    );
    await rig.wear(halloween);
    final gallery = await _gallery(rig);
    expect(plain(gallery).last, 'Halloween');
    expect(gallery.unsaved, isEmpty, reason: 'nothing is lost');
    expect(
      rig.worn.showing(Brightness.dark).tokens.backdrop,
      AppBackdrop.halloweenWebs,
    );

    await rig.wear(const ThemeSlot.plainDark());
    expect(plain(await _gallery(rig)).last, 'Halloween');
    final kept = ThemeSelection.fromJsonText(rig.selection.toJsonText())!;
    expect(kept.dark.name, 'Dark');
    expect(kept.usedHalloween, isTrue, reason: 'it survives a restart');
  });

  test('a shared theme says why it cannot be used', () async {
    final gallery = await _gallery(
      _rig([
        sharedFile('t1', 'Faint', failingDocument().toJson()),
        sharedFile('t2', 'Later', {'format': 'something newer'}),
      ]),
    );
    expect(gallery.space.map((e) => (e.broken, e.slot)), [
      (ThemeBroken.contrast, null),
      (ThemeBroken.unreadable, null),
    ]);
    expect(gallery.space.first.copyable, isNotNull);
    expect(gallery.space.last.copyable, isNull);
  });

  for (final (name, document) in [
    ('an official', ShippedThemes.dusk),
    ('a plain', builtInDocument(AppThemeChoice.forest)),
  ]) {
    test('$name theme shared as the default shows once', () async {
      final copy = document.copyWith(author: 'slim-m');
      final rig = _rig([shared('t1', copy)], defaultId: 't1');
      final gallery = await _gallery(rig);
      expect(gallery.space, isEmpty);
      final entry = gallery.spaceDefault!;
      expect(entry.name, document.name);
      expect(entry.kind, isNot(ThemeKind.space));
      expect(entry.isWorn(rig.worn.showing(Brightness.light)), isFalse);
      expect(
        entry.isWorn(
          ThemeSlot(source: const SpaceThemeSource('t1'), document: copy),
        ),
        isTrue,
        reason: 'a follower wears the copy',
      );
    });
  }

  test('a member theme with a shipped name but other colours stays', () async {
    final other = themeDoc('Forest').copyWith(
      colours: {...themeDoc('Forest').colours, 'accent': Colors.white},
    );
    final gallery = await _gallery(_rig([shared('t1', other)]));
    expect(gallery.space.single.name, 'Forest');
  });

  test('a theme nothing holds is Not saved, while the list is known', () async {
    final rig = _rig([]);
    final gone = ThemeSlot(
      source: const SpaceThemeSource('t9'),
      document: themeDoc('Gone'),
    );
    await rig.wear(gone);
    rig.space.listFails = true;
    expect((await _gallery(rig)).unsaved, isEmpty);
    expect(
      rig.container.read(themeGalleryProvider).spaceState,
      SpaceThemesState.failed,
    );
    rig.space.listFails = false;
    rig.container.invalidate(spaceThemesProvider);
    await rig.container.read(spaceThemesProvider.future);
    expect(rig.container.read(themeGalleryProvider).unsaved.single.slot, gone);
  });

  test('a copy opens under its own name with the picture it had', () async {
    final rig = _rig([]);
    final gallery = await _gallery(rig);
    final seed = editorSeed(gallery.official.first)!;
    expect(seed.document.name, 'Dusk copy');
    expect(seed.document.author, '');
    expect(seed.picture, const OfficialPicture('dusk'));
    expect(seed.mineId, isNull);
    await rig.container.read(myThemesProvider.notifier).save(themeDoc('Moss'));
    final own = rig.container.read(themeGalleryProvider).mine.single;
    expect(editorSeed(own)!.document.name, 'Moss');
    expect(editorSeed(own)!.mineId, isNotNull);
  });

  test('a file error lists three problems and counts the rest', () {
    final error = themeFileError('a.json', [
      'one',
      'two',
      'three',
      'four',
      'x',
    ]);
    expect(error.message, 'Could not open a.json.');
    expect(error.detail, 'one\ntwo\nthree\nAnd 2 more.');
  });

  test(
    'an app whose shipped themes cannot be read still has the rest',
    () async {
      final rig = ThemesRig(assets: ShippedThemes(broken: true));
      final gallery = await _gallery(rig);
      expect(gallery.official, isEmpty);
      expect(gallery.plain, hasLength(6));
    },
  );

  test('a member theme read once is not read again until it changes', () async {
    final rig = _rig([shared('t1', themeDoc('Pine'))]);
    final before = (await _gallery(rig)).space.single.copyable;
    await rig.wear(const ThemeSlot.plainLight());
    final after = rig.container.read(themeGalleryProvider).space.single;
    expect(after.copyable, same(before));
  });
}
