// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Themes gallery's snapshot fixture: Dark applied, Harbour and Sand in
/// Mine, four Space themes (one with a picture, one failing contrast), and
/// Nick signed in as an administrator.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart' show WidgetTester;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/official_themes.dart';
import 'package:slimm_app/src/features/settings/providers/recent_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_file_io.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/file_asset_bundle.dart';

ThemeDocument themeFixture(
  String name,
  String base, {
  Color? accent,
  String author = '',
}) {
  final document = ThemeDocument.of(
    themeBases[base]!,
    name: name,
    author: author,
    base: base,
    brightness: base == 'light' ? Brightness.light : Brightness.dark,
  );
  if (accent == null) return document;
  return document.copyWith(
    colours: {
      ...document.colours,
      'accent': accent,
      'accentFill': accent,
      'focusRing': accent,
      'accentSoft': Color.lerp(document.colours['surfaceBase'], accent, 0.16)!,
    },
  );
}

/// The Space default, as the store lists it.
final pineAtDusk = themeFixture('Pine at dusk', 'forest', author: 'Ada');

final harbour = themeFixture(
  'Harbour',
  'dark',
  accent: const Color(0xFF2BB3A3),
);
final sand = themeFixture('Sand', 'light', accent: const Color(0xFF9A6B1F));
final lilac = themeFixture('Lilac', 'catppuccin');
final pumpkin = themeFixture('Pumpkin', 'halloween', author: 'Ren');

Map<String, dynamic> _paper() {
  final document = themeFixture('Paper', 'light', author: 'Grace');
  return document
      .copyWith(
        colours: {
          ...document.colours,
          'textPrimary': document.colours['surfaceBase']!,
        },
      )
      .toJson();
}

Map<String, dynamic> _stored(
  String id,
  String name,
  String author,
  Map<String, dynamic> file, {
  bool picture = false,
}) => {
  'id': id,
  'name': name,
  'author_id': 'user-${author.toLowerCase()}',
  'author_name': author,
  'created_at': 1,
  'has_picture': picture,
  'theme': file,
};

final _store = api.SpaceThemeList.fromJson({
  'default_theme_id': 'pine',
  'themes': [
    _stored('pine', 'Pine at dusk', 'Ada', pineAtDusk.toJson(), picture: true),
    _stored(
      'mocha',
      'Mine',
      'Nick',
      themeFixture('Mine', 'catppuccin').toJson(),
    ),
    _stored('pumpkin', 'Pumpkin', 'Ren', pumpkin.toJson()),
    _stored('paper', 'Paper', 'Grace', _paper()),
  ],
});

final Uint8List _picture = File(
  'test/fixtures/background_forest.png',
).readAsBytesSync();

class _Mine extends MyThemesController {
  _Mine(this.seeded);

  final List<MyTheme> seeded;

  @override
  List<MyTheme> build() {
    super.build();
    return seeded;
  }
}

class _Selection extends ThemeSelectionController {
  _Selection(this.seeded);

  final ThemeSelection seeded;

  @override
  ThemeSelection build() {
    super.build();
    return seeded;
  }
}

class _SpaceDefault extends SpaceDefaultSlotController {
  _SpaceDefault(this.seeded);

  final ThemeSlot? seeded;

  @override
  ThemeSlot? build() {
    super.build();
    return seeded;
  }
}

class _Recent extends RecentThemesController {
  _Recent(this.seeded);

  final List<ThemeSlot> seeded;

  @override
  List<RecentTheme> build() {
    super.build();
    return [
      for (final slot in seeded)
        RecentTheme(source: slot.source, theme: slot.document),
    ];
  }
}

/// The Space default as a member wears it.
final pineSlot = ThemeSlot(
  source: const SpaceThemeSource('pine'),
  document: pineAtDusk,
);

ThemeSlot mineSlot(String id, ThemeDocument document) =>
    ThemeSlot(source: MineThemeSource(id), document: document);

/// An official theme as it is worn, read from the files the app ships.
ThemeSlot officialSlot(String id) {
  final document = parseThemeFile(
    File('assets/themes/$id/theme.json').readAsStringSync(),
  ).document!;
  return ThemeSlot(
    source: OfficialThemeSource(id),
    document: document,
    picture: document.picture == null ? null : OfficialPicture(id),
  );
}

/// [slot] worn as the only theme.
ThemeSelection wearing(ThemeSlot slot) => const ThemeSelection().copyWith(
  mode: themeModeOf(slot.brightness),
  light: slot.brightness == Brightness.light ? slot : null,
  dark: slot.brightness == Brightness.dark ? slot : null,
  following: false,
);

const plainlyDark = ThemeSelection(mode: ThemeMode.dark, following: false);

/// Dark and Light by the device, which is what a capture's theme decides.
const byDevice = ThemeSelection(following: false);

/// Pictures decode outside the fake clock.
Future<void> decodePictures(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
  }
}

/// What a capture changes from the fixture.
List<Override> themesFixture({
  bool mine = true,
  bool store = true,
  bool emptyStore = false,
  ThemeSelection selection = byDevice,
  List<ThemeSlot> recent = const [],
  ThemeFilePick? pick,
}) => [
  themeAssetsProvider.overrideWithValue(FileAssetBundle()),
  meProvider.overrideWith(
    (ref) async => const api.Me(
      id: 'user-nick',
      username: 'nick',
      displayName: 'Nick',
      createdAt: 0,
      permissions: Perm.manageServer,
    ),
  ),
  themeSelectionProvider.overrideWith(() => _Selection(selection)),
  spaceDefaultSlotProvider.overrideWith(
    () => _SpaceDefault(store && !emptyStore ? pineSlot : null),
  ),
  recentThemesProvider.overrideWith(() => _Recent(recent)),
  myThemesProvider.overrideWith(
    () => _Mine([
      if (mine) ...[
        MyTheme(id: 'harbour', document: harbour),
        MyTheme(id: 'sand', document: sand),
      ],
    ]),
  ),
  if (store)
    spaceThemesProvider.overrideWith(
      (ref) async => emptyStore
          ? api.SpaceThemeList.fromJson({'themes': <Object>[]})
          : _store,
    ),
  spaceThemePictureProvider.overrideWith((ref, id) async => _picture),
  if (pick != null) themeFilePickerProvider.overrideWithValue(() async => pick),
];

/// A file with more problems than the error lists.
final badFile = ThemeFilePick(
  fileName: 'lilac.json',
  bytes: utf8.encode(
    jsonEncode({
      'format': 'slimm-theme',
      'version': 1,
      'name': 'Lilac',
      'tokens': {'accent': 'purple'},
    }),
  ),
);
