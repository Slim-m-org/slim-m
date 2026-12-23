// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The claim on a database file is shared, so whoever asks first must not tie it to its own clock.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

const _file = 'hold-zone.sqlite';

Future<ReleaseHold> _slowClaim(String _) async {
  await Future<void>.delayed(const Duration(milliseconds: 1));
  return () async {};
}

void main() {
  testWidgets('a widget test takes the first hold and ends', (tester) async {
    holdDatabase(_file, claim: _slowClaim);
  });

  test('the next one to open the file is not left waiting', () async {
    final hold = holdDatabase(_file, claim: _slowClaim);
    await hold.ready.timeout(const Duration(seconds: 5));
    await hold.release();
  });
}
