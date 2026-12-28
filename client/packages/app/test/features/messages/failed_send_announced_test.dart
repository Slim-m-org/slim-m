// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message that fails to send is said by a screen reader, as a live region
/// of its own, so it is spoken when it appears and not again on each rebuild.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fixture.dart';

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<({ProviderContainer container, Future<void> Function() close})> _shell(
  WidgetTester tester, {
  Future<void> Function(SlimmDatabase db, ProviderContainer container)? before,
}) async {
  tester.view.physicalSize = const Size(1200, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final semantics = tester.ensureSemantics();
  final fixture = await fixtureContainer();
  await before?.call(fixture.db, fixture.container);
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
  return (
    container: fixture.container,
    close: () async {
      semantics.dispose();
      fixture.container.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      await fixture.db.close();
    },
  );
}

Future<void> _addPending(ProviderContainer container) async {
  final store = await container.read(storeProvider.future);
  await store.addPending(
    id: 'm-new',
    channelId: 'c-general',
    authorId: 'user-nick',
    content: 'is anybody there',
  );
}

Future<void> _fail(ProviderContainer container) async {
  final store = await container.read(storeProvider.future);
  await store.markFailed('m-new', reason: 'Could not reach the server.');
}

final _said = find.bySemanticsLabel(RegExp('^Message not sent'));

void main() {
  testWidgets('a send that fails is announced, and Retry stays a button', (
    tester,
  ) async {
    final app = await _shell(tester);
    await _addPending(app.container);
    await _frames(tester);
    expect(_said, findsNothing);

    await _fail(app.container);
    await _frames(tester);

    expect(_said, findsOneWidget);
    final node = tester.getSemantics(_said);
    expect(node.label, 'Message not sent. Could not reach the server.');
    expect(node.flagsCollection.isLiveRegion, isTrue);
    expect(find.bySemanticsLabel('Retry'), findsOneWidget);
    await app.close();
  });

  testWidgets('a failure from earlier is read in place, not announced', (
    tester,
  ) async {
    final app = await _shell(
      tester,
      before: (db, container) async {
        await _addPending(container);
        await _fail(container);
      },
    );

    expect(_said, findsOneWidget);
    expect(tester.getSemantics(_said).flagsCollection.isLiveRegion, isFalse);
    await app.close();
  });
}
