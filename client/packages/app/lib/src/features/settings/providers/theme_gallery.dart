// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Themes page's model: the slim-m set, the plain themes, the person's
/// own and the Space's, each once.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show Brightness;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show AppThemeChoice;
import '../../background/providers/theme_picture_ref.dart';
import 'my_themes.dart';
import 'official_themes.dart';
import 'theme_labels.dart';
import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_source.dart';
import 'theme_store.dart';

/// The plain themes, in the order the page shows them. Halloween is a
/// built-in too but no longer offered; whoever wears it keeps it.
const plainThemes = [
  AppThemeChoice.light,
  AppThemeChoice.dark,
  AppThemeChoice.softDark,
  AppThemeChoice.trueBlack,
  AppThemeChoice.catppuccin,
  AppThemeChoice.forest,
];

enum ThemeKind { official, plain, mine, unsaved, space }

/// Why a Space theme cannot be used.
enum ThemeBroken { contrast, unreadable }

enum SpaceThemesState { loading, failed, loaded }

class ThemeEntry {
  const ThemeEntry({
    required this.kind,
    required this.name,
    this.slot,
    this.author,
    this.authorId,
    this.spaceId,
    this.isSpaceDefault = false,
    this.broken,
    this.copyable,
    this.credit,
  });

  final ThemeKind kind;
  final String name;

  /// What using it wears; null for a theme that cannot be used.
  final ThemeSlot? slot;

  /// The member who shared a Space theme.
  final String? author;
  final String? authorId;

  /// Its id in the Space, also for a slim-m or plain theme an admin made the
  /// default, whose shared copy is not listed a second time.
  final String? spaceId;
  final bool isSpaceDefault;
  final ThemeBroken? broken;

  /// The file a copy starts from, also when only the contrast floors stop its use.
  final ThemeDocument? copyable;
  final ThemeCredit? credit;

  /// One the app brings along, rather than one a person made.
  bool get isShipped => kind == ThemeKind.official || kind == ThemeKind.plain;

  /// Stable across rebuilds, for keys.
  String get id => slot?.source.key ?? 'space:$spaceId';

  Brightness? get brightness => slot?.brightness ?? copyable?.brightness;

  /// Whether [worn] is this theme, by its own source or its copy in the Space.
  bool isWorn(ThemeSlot worn) {
    final source = worn.source;
    if (slot?.source == source) return true;
    return spaceId != null &&
        source is SpaceThemeSource &&
        source.id == spaceId;
  }

  ThemeEntry _inSpace(api.SpaceTheme shared, {required bool isDefault}) =>
      ThemeEntry(
        kind: kind,
        name: name,
        slot: slot,
        spaceId: shared.id,
        authorId: shared.authorId,
        isSpaceDefault: isDefault,
        copyable: copyable,
        credit: credit,
      );
}

class ThemeGallery {
  const ThemeGallery({
    required this.official,
    required this.plain,
    required this.unsaved,
    required this.mine,
    required this.space,
    required this.spaceState,
  });

  final List<ThemeEntry> official;
  final List<ThemeEntry> plain;

  /// Worn here, while nothing on this device or in the Space holds them.
  final List<ThemeEntry> unsaved;
  final List<ThemeEntry> mine;
  final List<ThemeEntry> space;
  final SpaceThemesState spaceState;

  /// Every theme in the page's order.
  List<ThemeEntry> get all => [
    ...official,
    ...plain,
    ...unsaved,
    ...mine,
    ...space,
  ];

  ThemeEntry? get spaceDefault =>
      all.where((e) => e.isSpaceDefault).firstOrNull;

  ThemeEntry? entryOf(ThemeSlot worn) =>
      all.where((e) => e.isWorn(worn)).firstOrNull;

  /// Only the themes of one [kind], for the Light theme and Dark theme pages.
  ThemeGallery only(Brightness? kind) {
    if (kind == null) return this;
    List<ThemeEntry> keep(List<ThemeEntry> entries) => [
      for (final e in entries)
        if (e.brightness == null || e.brightness == kind) e,
    ];
    return ThemeGallery(
      official: keep(official),
      plain: keep(plain),
      unsaved: keep(unsaved),
      mine: keep(mine),
      space: keep(space),
      spaceState: spaceState,
    );
  }
}

/// A Space theme's file: the document, and why it cannot be used if so.
typedef _SpaceRead = ({ThemeDocument? document, ThemeBroken? broken});

/// Each Space theme's file, read once per id and text.
class _SpaceReads {
  final _byId = <String, ({String text, _SpaceRead read})>{};

  _SpaceRead of(api.SpaceTheme theme) {
    final text = jsonEncode(theme.theme);
    final kept = _byId[theme.id];
    if (kept != null && kept.text == text) return kept.read;
    final strict = parseThemeJson(theme.theme).document;
    final document =
        strict ?? parseThemeJson(theme.theme, checkContrast: false).document;
    final read = (
      document: document,
      broken: strict != null
          ? null
          : document == null
          ? ThemeBroken.unreadable
          : ThemeBroken.contrast,
    );
    _byId[theme.id] = (text: text, read: read);
    return read;
  }
}

final _spaceReadsProvider = Provider.autoDispose((ref) => _SpaceReads());

final themeGalleryProvider = Provider.autoDispose<ThemeGallery>((ref) {
  final store = ref.watch(spaceThemesProvider);
  final list = store.valueOrNull;
  final reads = ref.watch(_spaceReadsProvider);
  final shipped = ref.watch(officialThemesProvider);
  final set = shipped.valueOrNull ?? const <OfficialTheme>[];
  final mine = ref.watch(myThemesProvider);
  final folded = <api.SpaceTheme>{};
  ThemeEntry fold(ThemeEntry entry) {
    final copies = [
      for (final t in list?.themes ?? const <api.SpaceTheme>[])
        if (_sameTheme(reads.of(t).document, entry.copyable!)) t,
    ];
    if (copies.isEmpty) return entry;
    folded.addAll(copies);
    final asDefault = copies
        .where((t) => t.id == list?.defaultThemeId)
        .firstOrNull;
    return entry._inSpace(
      asDefault ?? copies.first,
      isDefault: asDefault != null,
    );
  }

  final official = [for (final t in set) fold(_official(t))];
  final plain = [for (final choice in plainThemes) fold(_plain(choice))];
  final chosen = ref.watch(themeSelectionProvider);
  return ThemeGallery(
    official: official,
    plain: plain,
    unsaved: [
      for (final slot in [chosen.light, chosen.dark])
        if (_lost(slot, set, mine, shipped.isLoading ? null : list))
          _unsaved(slot),
    ],
    mine: [for (final t in mine) _mine(t)],
    space: [
      for (final t in list?.themes ?? const <api.SpaceTheme>[])
        if (!folded.contains(t))
          _space(t, reads.of(t), isDefault: t.id == list?.defaultThemeId),
    ],
    spaceState: store.hasValue
        ? SpaceThemesState.loaded
        : store.hasError
        ? SpaceThemesState.failed
        : SpaceThemesState.loading,
  );
});

/// The Space's copy of a shipped theme: the same look under the same name.
/// Whoever's name the server put on it says nothing about that.
bool _sameTheme(ThemeDocument? shared, ThemeDocument shipped) {
  if (shared == null || shared.name != shipped.name) return false;
  if (themeMatchText(shared.copyWith(author: '')) !=
      themeMatchText(shipped.copyWith(author: ''))) {
    return false;
  }
  final a = shared.picture;
  final b = shipped.picture;
  if (a == null || b == null) return a == null && b == null;
  return (a.dim - b.dim).abs() < 0.001 &&
      (a.blur - b.blur).abs() < 0.001 &&
      a.vignette == b.vignette;
}

/// Whether nothing holds the theme worn in [slot] any more. While a list has
/// not loaded, nothing is said to be gone from it.
bool _lost(
  ThemeSlot slot,
  List<OfficialTheme> set,
  List<MyTheme> mine,
  api.SpaceThemeList? list,
) => switch (slot.source) {
  BuiltInThemeSource() => false,
  OfficialThemeSource(:final id) => list != null && !set.any((t) => t.id == id),
  MineThemeSource(:final id) => !mine.any((t) => t.id == id),
  SpaceThemeSource(:final id) =>
    list != null && !list.themes.any((t) => t.id == id),
  FileThemeSource() => true,
};

ThemeSlot slotOfOfficial(OfficialTheme theme) => ThemeSlot(
  source: OfficialThemeSource(theme.id),
  document: theme.document,
  picture: theme.picture == null ? null : OfficialPicture(theme.id),
);

ThemeEntry _official(OfficialTheme theme) => ThemeEntry(
  kind: ThemeKind.official,
  name: theme.document.name,
  slot: slotOfOfficial(theme),
  copyable: theme.document,
  credit: theme.credit,
);

ThemeEntry _plain(AppThemeChoice choice) => ThemeEntry(
  kind: ThemeKind.plain,
  name: themeLabel(choice),
  slot: ThemeSlot(source: BuiltInThemeSource(choice)),
  copyable: builtInDocument(choice),
);

ThemeEntry _mine(MyTheme theme) => ThemeEntry(
  kind: ThemeKind.mine,
  name: theme.document.name,
  slot: slotOfMine(theme),
  copyable: theme.document,
);

ThemeEntry _unsaved(ThemeSlot slot) => ThemeEntry(
  kind: ThemeKind.unsaved,
  name: slot.name,
  slot: slot,
  copyable: slot.document,
);

ThemeEntry _space(
  api.SpaceTheme theme,
  _SpaceRead read, {
  required bool isDefault,
}) {
  final (:document, :broken) = read;
  final author = [
    theme.authorName.trim(),
    document?.author.trim() ?? '',
  ].where((name) => name.isNotEmpty).firstOrNull;
  return ThemeEntry(
    kind: ThemeKind.space,
    name: theme.name,
    slot: broken == null ? slotOfSpace(theme) : null,
    author: author,
    authorId: theme.authorId,
    spaceId: theme.id,
    isSpaceDefault: isDefault,
    broken: broken,
    copyable: document,
  );
}
