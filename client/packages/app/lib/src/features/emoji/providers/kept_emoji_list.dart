// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The last emoji list a server gave, kept on the device so that a message has its pictures
/// before the server has answered, or while it cannot.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/media_disk_caches.dart';

String _keyOf(Uri server) => serverScopedKey(server, 'slimm.emoji_list');

final _fromDevice = Expando<bool>();

/// Whether [list] is one [keptEmojiList] gave, which the server may have outgrown.
bool isKeptEmojiList(List<api.CustomEmoji> list) => _fromDevice[list] ?? false;

/// Null when nothing is kept, or what is kept cannot be read.
List<api.CustomEmoji>? keptEmojiList(SharedPreferences prefs, Uri server) {
  final kept = prefs.getString(_keyOf(server));
  if (kept == null) return null;
  try {
    final list = [
      for (final entry in jsonDecode(kept) as List<Object?>)
        api.CustomEmoji.fromJson(entry! as Map<String, dynamic>),
    ];
    _fromDevice[list] = true;
    return list;
  } catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.data,
      'Could not read the kept emoji list',
      error,
      stack,
    );
    return null;
  }
}

Future<void> keepEmojiList(
  SharedPreferences prefs,
  Uri server,
  List<api.CustomEmoji> list,
) async {
  final written = jsonEncode([for (final emoji in list) emoji.toJson()]);
  if (prefs.getString(_keyOf(server)) == written) return;
  await prefs.setString(_keyOf(server), written);
}

Future<void> forgetEmojiList(SharedPreferences prefs, Uri server) =>
    prefs.remove(_keyOf(server));
