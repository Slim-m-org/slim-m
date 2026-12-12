// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The viewer's per-person choice to watch or not watch a screen share.
library;

import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferences;

/// Most people remembered; the least recently chosen are forgotten first.
const kMaxShareChoices = 200;

/// Where choices outlive a call, keyed by sharer identity: true watches, false does not.
abstract interface class ShareChoiceStore {
  /// Null while the store cannot be read yet.
  Map<String, bool>? load();
  void save(Map<String, bool> choices);
}

/// Choices kept in preferences under one server, so another deployment's people never match.
class PrefsShareChoiceStore implements ShareChoiceStore {
  PrefsShareChoiceStore(this._prefs, String serverScope)
    : _key = 'slimm.voice.share_watch_choices.$serverScope';

  final SharedPreferences? Function() _prefs;
  final String _key;

  @override
  Map<String, bool>? load() {
    final prefs = _prefs();
    if (prefs == null) return null;
    final out = <String, bool>{};
    for (final entry in prefs.getStringList(_key) ?? const <String>[]) {
      final at = entry.lastIndexOf('=');
      if (at <= 0) continue;
      out[entry.substring(0, at)] = entry.substring(at + 1) == '1';
    }
    return out;
  }

  @override
  void save(Map<String, bool> choices) {
    final entries = [
      for (final e in choices.entries) '${e.key}=${e.value ? 1 : 0}',
    ];
    _prefs()?.setStringList(_key, entries);
  }
}
