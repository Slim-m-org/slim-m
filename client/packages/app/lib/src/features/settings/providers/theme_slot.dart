// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One theme as it is used here: where it came from, its file, and its
/// picture. A built-in is only its name.
library;

import 'package:flutter/foundation.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show AppThemeChoice;
import '../../background/providers/theme_picture_ref.dart';
import 'theme_labels.dart';
import 'theme_source.dart';

@immutable
class ThemeSlot {
  const ThemeSlot({required this.source, this.document, this.picture});

  const ThemeSlot.plainLight()
    : this(source: const BuiltInThemeSource(AppThemeChoice.light));

  const ThemeSlot.plainDark()
    : this(source: const BuiltInThemeSource(AppThemeChoice.dark));

  final ThemeSource source;

  /// Kept with the slot, so a theme somebody removes elsewhere stays in use here.
  final ThemeDocument? document;

  /// The picture, whose treatment is in [document].
  final ThemePictureRef? picture;

  AppThemeChoice get _choice => switch (source) {
    BuiltInThemeSource(:final choice) => choice,
    _ => AppThemeChoice.dark,
  };

  String get name => document?.name ?? themeLabel(_choice);

  AppTokens get tokens =>
      document?.tokens ?? themeBases[themeBaseOf(_choice)] ?? AppTokens.dark;

  Brightness get brightness =>
      document?.brightness ??
      (_choice == AppThemeChoice.light ? Brightness.light : Brightness.dark);

  /// How the picture is treated; null without one.
  ThemePicture? get treatment => picture == null ? null : document?.picture;

  Map<String, dynamic> toJson() => {
    'source': source.key,
    if (document case final d?) 'theme': d.withoutPictureData().toJson(),
    if (picture case final p?) 'picture': p.key,
  };

  /// Null when this version cannot read it.
  static ThemeSlot? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final key = raw['source'];
    final source = key is String ? ThemeSource.parse(key) : null;
    if (source == null) return null;
    final document = raw['theme'] == null
        ? null
        : parseThemeJson(raw['theme'], checkContrast: false).document;
    if (source is BuiltInThemeSource) {
      return themeBaseOf(source.choice) == null
          ? null
          : ThemeSlot(source: source);
    }
    if (document == null) return null;
    return ThemeSlot(
      source: source,
      document: document,
      picture: ThemePictureRef.parse(raw['picture']),
    );
  }
}

/// A built-in's file, for a copy of it.
ThemeDocument builtInDocument(AppThemeChoice choice) {
  final base = themeBaseOf(choice)!;
  return ThemeDocument.of(
    themeBases[base]!,
    name: themeLabel(choice),
    author: '',
    base: base,
    brightness: base == 'light' ? Brightness.light : Brightness.dark,
  );
}
