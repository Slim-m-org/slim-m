// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Preferences that belong to one Space rather than to the device.
/// See docs/decisions/0070-space-scoped-settings.md for the classification.
library;

import 'package:shared_preferences/shared_preferences.dart';

/// Every key whose value is kept per Space. A key not listed here is device-wide.
const Set<String> spaceScopedKeys = {
  'slimm.appearance.theme',
  'slimm.appearance.theme_selection',
  'slimm.appearance.space_default_slot',
  'slimm.appearance.space_default_theme',
  'slimm.appearance.recent_themes',
  'slimm.appearance.time_format',
  'slimm.appearance.message_density',
  'slimm.appearance.group_spacing',
  'slimm.appearance.continuation_marker',
  'slimm.notifications.ui_sounds_enabled',
  'slimm.notifications.haptics_enabled',
  'slimm.notifications.message_sounds_enabled',
  'slimm.notifications.desktop_message_text',
  'slimm.modules.sound_enabled',
  'slimm.modules.show_member_badges',
  'slimm.modules.show_profile_sections',
  'slimm.performance.media_autodownload',
  'slimm.performance.gif_autoplay',
  'slimm.performance.link_previews',
  'slimm.composer.reply_mention',
  'slimm.voice.join_leave_sounds_enabled',
  'slimm.voice.hold_music_enabled',
  'slimm.voice.hold_music_track',
  'slimm.voice.hold_music_volume',
  'slimm.voice.hold_music_unsent',
  'slimm.voice.call_ring_sound_enabled',
  'slimm.voice.soundboard_sounds',
  'slimm.voice.soundboard_volume',
  'slimm.voice.call_in_progress',
};

/// Where [key] is stored for the Space at [origin].
String spaceScopedKey(String origin, String key) => '$_prefix$origin.$key';

const _prefix = 'slimm.space.';

/// Every Space that has a value of its own here, signed in or not.
Set<String> originsWithPreferences(SharedPreferences prefs) => {
  for (final stored in prefs.getKeys())
    if (stored.startsWith(_prefix))
      for (final key in spaceScopedKeys)
        if (stored.endsWith('.$key') &&
            stored.length > _prefix.length + key.length + 1)
          stored.substring(_prefix.length, stored.length - key.length - 1),
};

String _removedMarker(String scoped) => '$scoped.removed';

/// Reads and writes [spaceScopedKeys] under the current Space's own key.
///
/// A Space that has not stored a value yet reads the device-level one, which is
/// how values saved before preferences were per Space carry over to every Space.
/// A removal leaves a marker so that fallback does not bring the value back.
class SpaceScopedPreferences implements SharedPreferences {
  SpaceScopedPreferences(this._base, this._origin);

  final SharedPreferences _base;

  /// The store every Space on this device shares.
  SharedPreferences get device => _base;

  /// Resolved on every call: an account is filed after its container exists.
  final String? Function() _origin;

  String? _scopedKey(String key) {
    final origin = _origin();
    if (origin == null || !spaceScopedKeys.contains(key)) return null;
    return spaceScopedKey(origin, key);
  }

  T? _read<T>(String key, T? Function(String key) get) {
    final scoped = _scopedKey(key);
    if (scoped == null) return get(key);
    if (_base.containsKey(scoped)) return get(scoped);
    return _base.containsKey(_removedMarker(scoped)) ? null : get(key);
  }

  Future<bool> _write(String key, Future<bool> Function(String key) set) async {
    final scoped = _scopedKey(key);
    if (scoped == null) return set(key);
    final marker = _removedMarker(scoped);
    final written = set(scoped);
    if (_base.containsKey(marker)) await _base.remove(marker);
    return written;
  }

  @override
  Set<String> getKeys() => _base.getKeys();

  @override
  Object? get(String key) => _read(key, _base.get);

  @override
  bool? getBool(String key) => _read(key, _base.getBool);

  @override
  int? getInt(String key) => _read(key, _base.getInt);

  @override
  double? getDouble(String key) => _read(key, _base.getDouble);

  @override
  String? getString(String key) => _read(key, _base.getString);

  @override
  List<String>? getStringList(String key) => _read(key, _base.getStringList);

  @override
  bool containsKey(String key) {
    final scoped = _scopedKey(key);
    if (scoped == null) return _base.containsKey(key);
    if (_base.containsKey(scoped)) return true;
    return !_base.containsKey(_removedMarker(scoped)) && _base.containsKey(key);
  }

  @override
  Future<bool> setBool(String key, bool value) =>
      _write(key, (k) => _base.setBool(k, value));

  @override
  Future<bool> setInt(String key, int value) =>
      _write(key, (k) => _base.setInt(k, value));

  @override
  Future<bool> setDouble(String key, double value) =>
      _write(key, (k) => _base.setDouble(k, value));

  @override
  Future<bool> setString(String key, String value) =>
      _write(key, (k) => _base.setString(k, value));

  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _write(key, (k) => _base.setStringList(k, value));

  @override
  Future<bool> remove(String key) async {
    final scoped = _scopedKey(key);
    if (scoped == null) return _base.remove(key);
    final removed = await _base.remove(scoped);
    if (!_base.containsKey(key)) return removed;
    return _base.setBool(_removedMarker(scoped), true);
  }

  // ignore: deprecated_member_use
  @override
  Future<bool> commit() async => true;

  @override
  Future<bool> clear() => _base.clear();

  @override
  Future<void> reload() => _base.reload();
}
