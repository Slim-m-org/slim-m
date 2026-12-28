// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message that fails to send is said by a screen reader, as a live region
/// of its own, so it is spoken when it appears and not again on each rebuild.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fixture.dart';

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

void main() {
  testWidgets('a send that fails is announced, and Retry stays a button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    final fixture = await fixtureContainer();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-general'),
          builder: appChromeBuilder,
        ),
      ),
    );
    await _frames(tester);
    final store = await fixture.container.read(storeProvider.future);
    await store.addPending(
      id: 'm-new',
      channelId: 'c-general',
      authorId: 'user-nick',
      content: 'is anybody there',
    );
    await _frames(tester);
    final said = find.bySemanticsLabel(RegExp('^Message not sent'));
    expect(said, findsNothing);

    await store.markFailed('m-new', reason: 'Could not reach the server.');
    await _frames(tester);

    expect(said, findsOneWidget);
    final node = tester.getSemantics(said);
    expect(node.label, 'Message not sent. Could not reach the server.');
    expect(node.flagsCollection.isLiveRegion, isTrue);
    expect(find.bySemanticsLabel('Retry'), findsOneWidget);

    semantics.dispose();
    fixture.container.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await fixture.db.close();
  });
}
