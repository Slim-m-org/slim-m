// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an older version stored, read as a [ThemeSelection]: one theme, and a
/// background picture that belonged to no theme. The picture moves into a
/// theme of the person's own, once, so nothing they chose is lost.
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show AppThemeChoice, themeChoiceKey;
import '../../background/providers/background_image_store.dart';
import '../../background/providers/theme_picture_ref.dart';
import 'my_themes.dart';
import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_source.dart';

const oldCustomThemeKey = 'slimm.appearance.custom_theme';
const oldCustomThemeSourceKey = 'slimm.appearance.custom_theme_source';
const oldSpaceDefaultThemeKey = 'slimm.appearance.space_default_theme';
const oldBackgroundKey = 'slimm.appearance.background.has_image';
const oldBackgroundDimKey = 'slimm.appearance.background.dim';
const oldBackgroundVignetteKey = 'slimm.appearance.background.vignette';
const oldBackgroundBlurKey = 'slimm.appearance.background.blur';
const oldBackgroundFromKey = 'slimm.appearance.background_from';

/// The themes a background already moved into, so deleting one stays deleted.
const carriedThemesKey = 'slimm.appearance.background_carried';

const _keptBackground = KeptPicture(legacyBackgroundName);

class ThemeCarryOver {
  const ThemeCarryOver(
    this.selection, {
    this.themes = const [],
    this.moved = false,
  });

  final ThemeSelection selection;

  /// Own themes to add, or to replace where one has the same id.
  final List<MyTheme> themes;

  /// Whether the background now belongs to own themes.
  final bool moved;
}

/// Changes nothing: the same stored values give the same answer every time.
/// Without [background] only the theme comes over.
ThemeCarryOver carryOverOldTheme(
  SharedPreferences prefs, {
  bool background = true,
}) {
  final worn = _oldTheme(prefs);
  final treatment = background ? _oldBackground(prefs) : null;
  if (treatment == null) return ThemeCarryOver(worn);
  final slots = switch (worn.mode) {
    _ when worn.following && oldSpaceDefault(prefs) != null => [
      oldSpaceDefault(prefs)!,
    ],
    ThemeMode.system => [worn.light, worn.dark],
    ThemeMode.light => [worn.light],
    ThemeMode.dark => [worn.dark],
  };
  if (slots case [final slot] when _broughtItself(prefs, slot)) {
    return ThemeCarryOver(
      worn.withSlot(
        ThemeSlot(
          source: slot.source,
          document: slot.document!.copyWith(picture: treatment),
          picture: _keptBackground,
        ),
      ),
    );
  }
  final mine = decodeMyThemes(prefs.getString(myThemesKey));
  final done = prefs.getStringList(carriedThemesKey) ?? const [];
  var selection = worn;
  final themes = <MyTheme>[];
  for (final slot in slots) {
    final id = _ownId(slot);
    final kept = mine.where((t) => t.id == id).firstOrNull;
    final carried = done.contains(id);
    // Deleted in another Space since: this one still wears it.
    final theme =
        (carried ? kept : null) ?? _withBackground(slot, id, treatment);
    if (!carried) themes.add(theme);
    selection = selection.withSlot(slotOfMine(theme));
  }
  final single = slots.length == 1 ? slots.single.brightness : null;
  return ThemeCarryOver(
    selection.copyWith(
      following: false,
      mode: single == null ? ThemeMode.system : themeModeOf(single),
    ),
    themes: themes,
    moved: true,
  );
}

/// Marks [themes] as carried on this device.
Future<void> rememberCarried(
  SharedPreferences prefs,
  List<MyTheme> themes,
) async {
  final done = prefs.getStringList(carriedThemesKey) ?? const [];
  await prefs.setStringList(
    carriedThemesKey,
    {...done, for (final t in themes) t.id}.toList(),
  );
}

/// The Space default an older version kept, which had no id beside it.
ThemeSlot? oldSpaceDefault(SharedPreferences prefs) {
  final document = _document(prefs, oldSpaceDefaultThemeKey);
  return document == null
      ? null
      : ThemeSlot(source: const SpaceThemeSource(''), document: document);
}

ThemeDocument? _document(SharedPreferences prefs, String key) {
  final text = prefs.getString(key);
  return text == null ? null : parseThemeFile(text).document;
}

ThemeSelection _oldTheme(SharedPreferences prefs) {
  final stored = prefs.getString(themeChoiceKey);
  final choice =
      AppThemeChoice.values.asNameMap()[stored] ?? AppThemeChoice.spaceDefault;
  switch (choice) {
    case AppThemeChoice.spaceDefault:
      return const ThemeSelection();
    case AppThemeChoice.system:
      return const ThemeSelection(following: false);
    case AppThemeChoice.custom:
      final document = _document(prefs, oldCustomThemeKey);
      if (document == null) return const ThemeSelection(following: false);
      return _only(
        ThemeSlot(source: _oldSource(prefs, document), document: document),
      );
    default:
      return _only(ThemeSlot(source: BuiltInThemeSource(choice)));
  }
}

ThemeSelection _only(ThemeSlot slot) => const ThemeSelection(
  following: false,
).withSlot(slot).copyWith(mode: themeModeOf(slot.brightness));

/// Before sources were stored, a theme that matches one of the person's own
/// came from there.
ThemeSource _oldSource(SharedPreferences prefs, ThemeDocument document) {
  final source = ThemeSource.parse(
    prefs.getString(oldCustomThemeSourceKey) ?? '',
  );
  if (source != null && source is! BuiltInThemeSource) return source;
  final text = themeMatchText(document);
  final own = decodeMyThemes(
    prefs.getString(myThemesKey),
  ).where((t) => themeMatchText(t.document) == text).firstOrNull;
  return own == null ? const FileThemeSource() : MineThemeSource(own.id);
}

ThemePicture? _oldBackground(SharedPreferences prefs) {
  if (!(prefs.getBool(oldBackgroundKey) ?? false)) return null;
  return ThemePicture(
    dim: (prefs.getDouble(oldBackgroundDimKey) ?? kBackgroundDefaultDim).clamp(
      0.0,
      kBackgroundMaxDim,
    ),
    vignette: prefs.getBool(oldBackgroundVignetteKey) ?? true,
    blur: (prefs.getDouble(oldBackgroundBlurKey) ?? 0).clamp(0.0, 1.0),
  );
}

/// A Space theme still worn with the picture it came with keeps being that
/// theme; the picture is its own, not the person's.
bool _broughtItself(SharedPreferences prefs, ThemeSlot slot) =>
    slot.source is SpaceThemeSource &&
    slot.document?.picture != null &&
    prefs.getString(oldBackgroundFromKey) == slot.document?.name;

/// The own theme a background moves into: the one worn when it is the
/// person's own, otherwise one named after the theme it lay behind.
String _ownId(ThemeSlot slot) => switch (slot.source) {
  MineThemeSource(:final id) => id,
  BuiltInThemeSource(:final choice) => 'carried-${choice.name}',
  _ => 'carried-${_digest(themeMatchText(slot.document!))}',
};

MyTheme _withBackground(ThemeSlot slot, String id, ThemePicture treatment) {
  final source = slot.source;
  final document = source is BuiltInThemeSource
      ? builtInDocument(source.choice)
      : slot.document!;
  final own = source is MineThemeSource;
  return MyTheme(
    id: id,
    document: document.copyWith(
      name: own ? document.name : _mine(document.name),
      author: '',
      picture: treatment,
    ),
    picture: _keptBackground.id,
  );
}

String _mine(String name) =>
    String.fromCharCodes('My $name'.runes.take(themeNameMaxChars));

/// The same on every run and platform, unlike a hash code.
String _digest(String text) => text.codeUnits
    .fold(7, (h, unit) => (h * 31 + unit) % 0x7fffffff)
    .toRadixString(36);
