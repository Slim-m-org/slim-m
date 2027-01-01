// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where this account had encrypted calls, kept on the device: a normal call there is asked about first.
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Belongs in no log and no debug report: it says who called whom.
String encryptedBeforeKey(String account) =>
    'slimm.voice.encrypted_before.$account';

/// The channels of encrypted calls, and the people of the direct ones.
class EncryptedBefore {
  EncryptedBefore(this._preferences);

  final Future<SharedPreferences> Function() _preferences;

  /// By account; what the device did not take stays true until the session changes.
  final _noted = <String, Set<String>>{};

  Future<Set<String>> of(String account) async {
    final noted = _noted[account] ??= {};
    noted.addAll(_storedIn(await _preferencesOrNull(), account));
    return noted;
  }

  Future<void> note(String account, String id) async {
    final noted = _noted[account] ??= {};
    if (!noted.add(id.toLowerCase())) return;
    final preferences = await _preferencesOrNull();
    noted.addAll(_storedIn(preferences, account));
    try {
      await preferences?.setStringList(
        encryptedBeforeKey(account),
        noted.toList(),
      );
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not keep where calls were encrypted',
        error,
        stack,
      );
    }
  }

  Iterable<String> _storedIn(SharedPreferences? preferences, String account) =>
      preferences?.getStringList(encryptedBeforeKey(account)) ?? const [];

  Future<SharedPreferences?> _preferencesOrNull() async {
    try {
      return await _preferences();
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not read where calls were encrypted',
        error,
        stack,
      );
      return null;
    }
  }
}
