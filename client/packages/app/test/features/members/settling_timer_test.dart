// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A burst of asks runs once, and nothing runs after the owner is gone.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/settling_timer.dart';

void main() {
  testWidgets('a schedule after dispose does nothing', (tester) async {
    var runs = 0;
    final timer = SettlingTimer(
      () => runs++,
      delay: const Duration(milliseconds: 300),
      limit: const Duration(seconds: 2),
    );
    timer.schedule();
    await tester.pump(const Duration(milliseconds: 300));
    expect(runs, 1);

    timer.dispose();
    timer.schedule();
    await tester.pump(const Duration(seconds: 3));
    expect(runs, 1);
  });
}
