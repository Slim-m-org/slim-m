// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Mine": the themes a person made or imported, kept on this device.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_design_system/design_system.dart';

import '../../../ids.dart';
import '../../../providers/preference_controller.dart';
import '../../../providers/providers.dart' show preferencesProvider;
import '../../background/providers/theme_picture_ref.dart';
import 'theme_slot.dart';
import 'theme_source.dart';
import 'theme_write_queue.dart';

const myThemesKey = 'slimm.appearance.my_themes';

/// The most a device keeps, so a stored list stays small enough to read at startup.
const myThemesMax = 50;

class MyTheme {
  const MyTheme({required this.id, required this.document, this.picture});

  final String id;

  /// The file, with the picture's treatment but never its bytes.
  final ThemeDocument document;

  /// The name its picture has in the device's store.
  final String? picture;
}

ThemeSlot slotOfMine(MyTheme theme) => ThemeSlot(
  source: MineThemeSource(theme.id),
  document: theme.document,
  picture: theme.picture == null ? null : KeptPicture(theme.picture!),
);

class MyThemesController extends Notifier<List<MyTheme>>
    implements RestorablePreference {
  var _disposed = false;

  @override
  List<MyTheme> build() {
    ref.onDispose(() => _disposed = true);
    return const [];
  }

  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (!_disposed) state = _stored(prefs);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not open the saved themes; using none',
        error,
        stack,
      );
    }
  }

  /// Stores [document] under [id], or as a new entry when [id] is null or
  /// unknown, with the picture kept as [picture].
  /// Returns the id, or null when the device already holds [myThemesMax].
  Future<String?> save(
    ThemeDocument document, {
    String? id,
    String? picture,
  }) async {
    final kept = picture == null
        ? document.copyWith(dropPicture: true)
        : document.withoutPictureData();
    return _change((themes) {
      final index = themes.indexWhere((t) => t.id == id);
      if (index < 0 && themes.length >= myThemesMax) return (themes, null);
      final saved = MyTheme(
        id: index < 0 ? newThemeId() : id!,
        document: kept,
        picture: picture,
      );
      return (_with(themes, saved), saved.id);
    });
  }

  /// Adds [themes] whatever the count. Only from inside [oneAtATime].
  Future<void> adopt(SharedPreferences prefs, List<MyTheme> themes) =>
      _write(prefs, themes.fold(_stored(prefs), _with));

  Future<void> remove(String id) => _change(
    (themes) => (
      [
        for (final t in themes)
          if (t.id != id) t,
      ],
      null,
    ),
  );

  /// Works on the stored list, not on [state]: another account may have
  /// changed it since this one read it.
  Future<T> _change<T>(
    (List<MyTheme>, T) Function(List<MyTheme> themes) change,
  ) async {
    final prefs = await ref.read(preferencesProvider.future);
    return oneAtATime(prefs, () async {
      final (next, answer) = change(_stored(prefs));
      await _write(prefs, next);
      return answer;
    });
  }

  Future<void> _write(SharedPreferences prefs, List<MyTheme> next) async {
    if (!_disposed) state = next;
    await prefs.setString(myThemesKey, _encode(next));
  }
}

List<MyTheme> _with(List<MyTheme> themes, MyTheme theme) => [
  for (final t in themes) t.id == theme.id ? theme : t,
  if (!themes.any((t) => t.id == theme.id)) theme,
];

/// None when the stored list is damaged, so a new one can take its place.
List<MyTheme> _stored(SharedPreferences prefs) {
  try {
    return decodeMyThemes(prefs.getString(myThemesKey));
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Could not read the saved themes; using none',
      error,
      stack,
    );
    return const [];
  }
}

String _encode(List<MyTheme> themes) => jsonEncode([
  for (final t in themes)
    {
      'id': t.id,
      'theme': t.document.toJson(),
      if (t.picture != null) 'picture': t.picture,
    },
]);

/// The themes [text] holds, leaving out any this version cannot read.
List<MyTheme> decodeMyThemes(String? text) {
  if (text == null) return const [];
  final raw = jsonDecode(text);
  if (raw is! List) return const [];
  final themes = <MyTheme>[];
  for (final entry in raw) {
    if (entry is! Map<String, dynamic>) continue;
    final id = entry['id'];
    final document = parseThemeJson(entry['theme']).document;
    final picture = entry['picture'];
    if (id is String && document != null) {
      themes.add(
        MyTheme(
          id: id,
          document: document,
          picture: picture is String ? picture : null,
        ),
      );
    }
  }
  return themes;
}

final myThemesProvider = NotifierProvider<MyThemesController, List<MyTheme>>(
  MyThemesController.new,
);
