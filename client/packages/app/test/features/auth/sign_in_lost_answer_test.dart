// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in page says "nothing was sent" only for a request that never left.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/widgets/sign_in_error.dart';

const _neverLeft = api.TransportException(
  'refused',
  fate: api.RequestFate.neverSent,
);
const _lost = api.TransportException(
  'closed',
  fate: api.RequestFate.maybeApplied,
);

Future<String> _said(api.ApiException error, {bool offline = false}) async =>
    (await explainSignInFailure(
      error,
      server: Uri.parse('https://space.example'),
      reach: (_) async => null,
      knownSpace: (_) async => false,
      offline: offline,
    )).$2;

void main() {
  for (final offline in [false, true]) {
    test('never sent (offline: $offline): nothing was sent', () async {
      expect(
        await _said(_neverLeft, offline: offline),
        contains('Nothing was sent.'),
      );
    });

    test('answer lost (offline: $offline): no such promise', () async {
      final said = await _said(_lost, offline: offline);
      expect(said, isNot(contains('Nothing was sent')));
      expect(said, contains('try signing in'));
    });
  }
}
