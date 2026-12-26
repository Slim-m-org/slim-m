// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which accounts may still take over what an older version stored: those the
/// device had at the first start of this one, each once. The old settings and
/// picture stay on the device, so a Space joined later would find them too.
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/space_scoped_preferences.dart';
import '../../accounts/providers/account.dart';
import '../../accounts/providers/account_server_moves.dart';

/// The origins still to come, written once at that first start.
const carryOverAccountsKey = 'slimm.appearance.background_carry_accounts';

/// Whether [origin] may carry over. Notes the accounts first when nothing
/// readable is noted: the [saved] ones, and any signed out since that left
/// settings here. Only from inside `oneAtATime`.
Future<bool> mayCarryOver(
  SharedPreferences prefs,
  String? origin,
  Iterable<String> saved,
) async {
  var noted = _noted(prefs);
  if (noted == null) {
    noted = {
      ...saved,
      ...originsWithPreferences(prefs),
    }.map(_today).toSet().toList();
    await prefs.setStringList(carryOverAccountsKey, noted);
  }
  return noted.contains(origin);
}

/// [origin] had its turn.
Future<void> endCarryOver(SharedPreferences prefs, String origin) async {
  final left = [...?_noted(prefs)?.where((o) => o != origin)];
  await prefs.setStringList(carryOverAccountsKey, left);
}

/// Where the server at [origin] is now, if it moved since.
String _today(String origin) => switch (movedServers[origin]) {
  final to? => originOf(to),
  null => origin,
};

List<String>? _noted(SharedPreferences prefs) {
  try {
    final noted = prefs.getStringList(carryOverAccountsKey);
    return noted?.map(_today).toList();
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Could not read which accounts carry their theme over; noting them anew',
      error,
      stack,
    );
    return null;
  }
}
