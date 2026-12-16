// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people whose stream or camera the viewer chose to hide, remembered across calls.
library;

import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferences;

/// Most people remembered; the least recently hidden are forgotten first.
const kMaxShareChoices = 200;

/// Where hides outlive a call, as sharer identities from least to most recent.
abstract interface class HiddenStreamStore {
  /// Null while the store cannot be read yet.
  List<String>? load();
  void save(List<String> hidden);
}

/// Hidden screen shares kept in preferences under one server, so another deployment's people never match.
///
/// Entries are `identity=0`; a legacy `identity=1` (a remembered watch) is ignored and dropped on load.
class PrefsHiddenSharesStore implements HiddenStreamStore {
  PrefsHiddenSharesStore(this._prefs, String serverScope)
    : _key = 'slimm.voice.share_watch_choices.$serverScope';

  final SharedPreferences? Function() _prefs;
  final String _key;

  @override
  List<String>? load() {
    final prefs = _prefs();
    if (prefs == null) return null;
    final stored = prefs.getStringList(_key) ?? const <String>[];
    final hidden = <String>[];
    for (final entry in stored) {
      final at = entry.lastIndexOf('=');
      if (at <= 0 || entry.substring(at + 1) != '0') continue;
      hidden.add(entry.substring(0, at));
    }
    if (hidden.length != stored.length) save(hidden);
    return hidden;
  }

  @override
  void save(List<String> hidden) {
    _prefs()?.setStringList(_key, [for (final id in hidden) '$id=0']);
  }
}

/// Hidden cameras kept in preferences as bare identities.
class PrefsHiddenCamerasStore implements HiddenStreamStore {
  PrefsHiddenCamerasStore(this._prefs);

  static const key = 'slimm.voice.hidden_cameras';

  final SharedPreferences? Function() _prefs;

  @override
  List<String>? load() {
    final prefs = _prefs();
    if (prefs == null) return null;
    return prefs.getStringList(key) ?? const <String>[];
  }

  @override
  void save(List<String> hidden) => _prefs()?.setStringList(key, hidden);
}
