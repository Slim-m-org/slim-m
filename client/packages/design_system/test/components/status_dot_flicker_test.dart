// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A presence that flips back and forth faster than its fade shows each state once.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('a presence that comes back while it still fades shows once', (
    tester,
  ) async {
    for (final status in [
      AppPresence.online,
      AppPresence.away,
      AppPresence.online,
      AppPresence.dnd,
      AppPresence.online,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Center(child: AppStatusDot(status: status)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.takeException(), isNull);
      expect(find.byKey(ValueKey(status)), findsOneWidget);
    }
  });
}
