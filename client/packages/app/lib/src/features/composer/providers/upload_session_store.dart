// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the api's upload ledger keeps the sessions this device opened, so a
/// run that quit or crashed mid-upload lets the next one discard them on the
/// server instead of leaving them to hold a slot for a day.
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';

/// The preference key of [userId]'s open upload sessions.
String openUploadsKey(String userId) => 'slimm.uploads.open.$userId';

/// One list per account, read for whoever is signed in at the time.
class PreferencesUploadSessionStore implements UploadSessionStore {
  PreferencesUploadSessionStore(this._preferences, this._account);

  final Future<SharedPreferences> Function() _preferences;
  final String? Function() _account;

  @override
  Future<List<String>> read() async {
    final account = _account();
    if (account == null) return const [];
    return (await _preferences()).getStringList(openUploadsKey(account)) ??
        const [];
  }

  @override
  Future<void> write(List<String> ids) async {
    final account = _account();
    if (account == null) return;
    final preferences = await _preferences();
    final key = openUploadsKey(account);
    ids.isEmpty
        ? await preferences.remove(key)
        : await preferences.setStringList(key, ids);
  }
}
