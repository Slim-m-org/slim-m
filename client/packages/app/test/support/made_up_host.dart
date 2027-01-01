// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The host of a Space in the states both sides agreed on, from the server's
/// own test file.
library;

import 'dart:convert';
import 'dart:io';

import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/host/providers/host.dart';

final _states =
    (jsonDecode(
              File(
                '../../../crates/slimm-server/tests/fixtures/host_line.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>)['states']
        as Map<String, dynamic>;

/// The name of every state.
Iterable<String> get hostStates => _states.keys;

/// The answer to `GET /host` in [state]; [more] replaces fields.
Map<String, dynamic> exampleHost(
  String state, [
  Map<String, dynamic> more = const {},
]) => {
  ...jsonDecode(jsonEncode(_states[state])) as Map<String, dynamic>,
  'reset': null,
  'is_away': false,
  ...more,
};

/// Always the same answer, for a screen that only shows it.
class StillHost extends HostController {
  StillHost(this._json);

  final Map<String, dynamic>? _json;

  @override
  Future<Host?> build() async => switch (_json) {
    final json? => Host.fromJson(json),
    null => null,
  };
}
