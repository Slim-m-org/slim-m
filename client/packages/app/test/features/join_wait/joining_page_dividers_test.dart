// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server without the first-day limits gets no row for them, and no line for the missing row.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/screens/admin/joining_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/join_server.dart';

void main() {
  testWidgets('a limit the server does not send leaves no gap', (tester) async {
    final server = JoinServer(permissions: Perm.manageServer)..hasLimit = false;
    await pumpJoin(
      tester,
      server,
      const Scaffold(
        body: SingleChildScrollView(
          padding: EdgeInsets.all(16),
          child: JoiningPane(),
        ),
      ),
      size: const Size(900, 1800),
    );
    await tester.tap(find.text('More checks'));
    await settleJoin(tester);
    Finder row(String label) => find.byWidgetPredicate(
      (w) => w is SettingsToggleRow && w.label == label,
    );
    final above = row('Require an email address');
    final below = row('Trial accounts');
    // One divider between the two, not one for each side of a row that is not there.
    expect(
      tester.getRect(below).top - tester.getRect(above).bottom,
      lessThanOrEqualTo(1),
    );
  });
}
