// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a silent server's answers are waited for with: one short line, never
/// a claim about what was not asked, and no spinner without end.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/offline_world.dart';

const _desktop = Size(1280, 800);
const _searchLine = 'Search needs a connection.';
const _earlierLine = 'Earlier messages need a connection.';

Future<void> _pass(WidgetTester tester, Duration time) async {
  await tester.pump(time);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _search(WidgetTester tester, String text) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(ChannelRail.surfaceKey),
      matching: find.text('Search'),
    ),
  );
  await _pass(tester, const Duration(milliseconds: 500));
  await tester.enterText(find.byKey(const Key('command-palette-input')), text);
  await _pass(tester, const Duration(milliseconds: 500));
}

void main() {
  for (final mood in [ServerMood.hang, ServerMood.gone]) {
    testWidgets('earlier messages wait as one quiet line (${mood.name})', (
      tester,
    ) async {
      final app = OfflineApp(OfflineServer(mood));
      await app.boot(tester, size: _desktop);
      final store = await app.container.read(storeProvider.future);
      await store.applyMessages([
        api.Message.fromJson(
          storedMessage('r1', 'c-random', 50, 'a late stored line'),
        ),
      ]);
      app.go(Routes.channel('c-random'));
      await _pass(tester, const Duration(seconds: 1));
      await _pass(tester, const Duration(seconds: 6));
      for (var i = 0; i < 13; i++) {
        expect(find.text(_earlierLine), findsOneWidget);
        expect(find.text('Loading earlier messages...'), findsNothing);
        expect(find.text('Could not load earlier messages.'), findsNothing);
        await _pass(tester, const Duration(seconds: 10));
      }
      await app.close(tester);
    });
  }

  testWidgets(
    'a channel stored from its first message claims no earlier ones',
    (tester) async {
      final app = OfflineApp(OfflineServer(ServerMood.gone));
      await app.boot(tester, size: _desktop);
      app.go(Routes.channel('c-general'));
      await _pass(tester, const Duration(seconds: 1));
      await _pass(tester, const Duration(seconds: 6));
      expect(find.text('and a second stored line'), findsOneWidget);
      expect(find.text(_earlierLine), findsNothing);
      await app.close(tester);
    },
  );

  testWidgets('a silent server gets a line for search, not "No matches."', (
    tester,
  ) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    await _search(tester, 'zebra');
    expect(find.text('No matches.'), findsNothing);

    await _pass(tester, const Duration(seconds: 5));
    expect(find.text(_searchLine), findsOneWidget);
    expect(find.text('No matches.'), findsNothing);

    // Past the request's own limit.
    for (var i = 0; i < 13; i++) {
      await _pass(tester, const Duration(seconds: 10));
    }
    expect(find.text(_searchLine), findsOneWidget);
    expect(find.text('Search failed.'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppSpinner && w.size == AppSpinnerSize.lg,
      ),
      findsNothing,
    );
    await app.close(tester);
  });

  testWidgets('local rows stand, with the line under them', (tester) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    await _search(tester, 'random');
    expect(find.text(_searchLine), findsNothing);

    await _pass(tester, const Duration(seconds: 5));
    expect(find.text(_searchLine), findsOneWidget);
    await app.close(tester);
  });
}
