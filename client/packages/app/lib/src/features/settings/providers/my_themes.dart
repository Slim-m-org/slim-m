// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Mine": the themes a person made or imported, kept on this device.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_design_system/design_system.dart';

import '../../../ids.dart';
import '../../../providers/preference_controller.dart';
import '../../../providers/providers.dart' show preferencesProvider;
import '../../background/providers/theme_picture_ref.dart';
import 'theme_slot.dart';
import 'theme_source.dart';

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
      final text = prefs.getString(myThemesKey);
      if (text == null || _disposed) return;
      state = decodeMyThemes(text);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read the saved themes; using none',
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
    final index = state.indexWhere((t) => t.id == id);
    if (index < 0 && state.length >= myThemesMax) return null;
    final saved = MyTheme(
      id: index < 0 ? newThemeId() : id!,
      document: kept,
      picture: picture,
    );
    await _put(saved);
    return saved.id;
  }

  /// Adds [themes] whatever the count, over what is stored rather than what
  /// this has read so far: startup restores run side by side.
  Future<void> adopt(List<MyTheme> themes) async {
    await restore();
    for (final theme in themes) {
      await _put(theme);
    }
  }

  Future<void> _put(MyTheme theme) => _write([
    for (final t in state) t.id == theme.id ? theme : t,
    if (!state.any((t) => t.id == theme.id)) theme,
  ]);

  Future<void> remove(String id) => _write([
    for (final t in state)
      if (t.id != id) t,
  ]);

  Future<void> _write(List<MyTheme> next) async {
    if (_disposed) return;
    state = next;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setString(myThemesKey, _encode(next));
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
