// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Back still leaves the channel after a window with the member drawer open
/// grew wide enough to lose the drawer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/screens/home_shell.dart';
import 'package:slimm_data/data.dart';

import '../settings/home_shell_harness.dart';

void main() {
  for (final (drawer, to) in [(false, 1280.0), (true, 1280.0), (true, 900.0)]) {
    testWidgets('drawer=$drawer 800 to $to, then back leaves the channel', (
      tester,
    ) async {
      final s = setup(httpClient: quietClient(), signedIn: true);
      await MessageStore(s.db).upsertChannels([
        const api.Channel(id: 'c1', name: 'room', kind: 'text', createdAt: 0),
      ]);
      await pumpAtWidth(tester, s.container, 800, location: '/channels/c1');
      await tester.pump(const Duration(milliseconds: 100));
      if (drawer) {
        Scaffold.of(
          tester.element(find.bySemanticsLabel('Show members')),
        ).openEndDrawer();
        await tester.pump(const Duration(milliseconds: 400));
      }
      tester.view.physicalSize = Size(to, 900);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      String where() => GoRouter.of(
        tester.element(find.byWidgetPredicate((w) => w is HomeShell)),
      ).routerDelegate.currentConfiguration.uri.toString();
      for (var i = 0; i < 3; i++) {
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(where(), '/channels');
      await teardown(tester, s.container, s.db);
    });
  }
}
