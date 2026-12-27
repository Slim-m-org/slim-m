// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a theme came from: a built-in, the slim-m set, the person's own, the
/// Space or a file, so the Themes page can mark the one in use.
library;

import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show AppThemeChoice;

sealed class ThemeSource {
  const ThemeSource();

  /// How the source is stored: `builtin:<name>`, `official:<id>`, `mine:<id>`, `space:<id>` or `file`.
  String get key;

  /// Null for a key this version does not know.
  static ThemeSource? parse(String key) {
    if (key == FileThemeSource._key) return const FileThemeSource();
    final colon = key.indexOf(':');
    if (colon < 0) return null;
    final rest = key.substring(colon + 1);
    if (rest.isEmpty) return null;
    return switch (key.substring(0, colon)) {
      'builtin' => switch (AppThemeChoice.values.asNameMap()[rest]) {
        final choice? => BuiltInThemeSource(choice),
        null => null,
      },
      'official' => OfficialThemeSource(rest),
      'mine' => MineThemeSource(rest),
      'space' => SpaceThemeSource(rest),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) => other is ThemeSource && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => key;
}

final class BuiltInThemeSource extends ThemeSource {
  const BuiltInThemeSource(this.choice);

  final AppThemeChoice choice;

  @override
  String get key => 'builtin:${choice.name}';
}

/// A theme slim-m makes, shipped with the app.
final class OfficialThemeSource extends ThemeSource {
  const OfficialThemeSource(this.id);

  final String id;

  @override
  String get key => 'official:$id';
}

final class MineThemeSource extends ThemeSource {
  const MineThemeSource(this.id);

  final String id;

  @override
  String get key => 'mine:$id';
}

final class SpaceThemeSource extends ThemeSource {
  const SpaceThemeSource(this.id);

  final String id;

  @override
  String get key => 'space:$id';
}

final class FileThemeSource extends ThemeSource {
  const FileThemeSource();

  static const _key = 'file';

  @override
  String get key => _key;
}

/// The text two theme files are compared by: colours and name, never the picture.
String themeMatchText(ThemeDocument document) =>
    document.copyWith(dropPicture: true).toJsonText();
