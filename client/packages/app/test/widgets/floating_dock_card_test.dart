// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The dock card's last row is the one a hand is on, so it holds still while rows come and go above it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';
import 'package:slimm_design_system/design_system.dart';

const _last = Key('last-row');

Widget _host(bool extra) => MaterialApp(
  theme: buildTheme(Brightness.dark, AppTokens.dark),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: FloatingDockCard(
        rows: [
          if (extra) const SizedBox(width: 200, height: 60),
          const SizedBox(key: _last, width: 200, height: 40),
        ],
      ),
    ),
  ),
);

void main() {
  testWidgets('a row added or taken above leaves the last one in place', (
    tester,
  ) async {
    await tester.pumpWidget(_host(false));
    final rest = tester.getRect(find.byKey(_last));
    for (final extra in [true, false]) {
      await tester.pumpWidget(_host(extra));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.getRect(find.byKey(_last)), rest, reason: 'frame $i');
      }
    }
  });
}
