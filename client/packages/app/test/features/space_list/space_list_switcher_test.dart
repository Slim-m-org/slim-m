// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The switcher with Spaces this device was never signed in to.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show TransportException;
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';

import 'space_list_app_rig.dart';
import 'space_list_rig.dart' show games;

void main() {
  testWidgets('a Space from the list shows signed out, a filed one once', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    expect(find.text('Games'), findsOneWidget);
    expect(find.text('games.example\nSigned out'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('tapping it opens its sign-in, with nothing filed before', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    await app.tap(tester, find.text('Games'));
    final container = app.h.host.active!.container;
    expect(container.read(chosenServerProvider), games.address);
    expect(container.read(offeredUsernameProvider), 'ann');
    expect(app.accounts, [firstOrigin, secondOrigin]);
    expect(app.h.host.canCancelAdd, isTrue);
  });

  testWidgets('removing it everywhere writes that down in the list', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Remove Games'));
    expect(find.text('Remove Games?'), findsOneWidget);
    final before = app.first.writes;
    await app.tap(tester, find.text('On all devices'));
    expect(
      app.keeper.saved.records.of(games.origin)!.state,
      SpaceRecordState.gone,
    );
    expect(app.first.writes, before + 1);
    expect(app.keeper.offered, isEmpty);
  });

  testWidgets('removing it here leaves the list alone', (tester) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Remove Games'));
    final before = app.first.writes;
    await app.tap(tester, find.text('On this device'));
    expect(app.keeper.offered, isEmpty);
    expect(app.first.writes, before);
  });

  testWidgets('signing out of a listed Space asks where from', (tester) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Sign out of Second'));
    expect(find.text('Sign out of Second?'), findsOneWidget);
    await app.tap(tester, find.text('Cancel'));
    expect(app.accounts, hasLength(2));

    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Sign out of Second'));
    await app.tap(tester, find.text('On this device'));
    expect(app.accounts, [firstOrigin]);
    expect([for (final s in app.keeper.offered) s.name], ['Games']);
  });

  testWidgets('the official Space asks nothing more', (tester) async {
    final app = await SpaceListApp.start(tester);
    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Sign out of First'));
    expect(app.accounts, [secondOrigin]);
  });

  testWidgets('offline, all devices is not called done', (tester) async {
    final app = await SpaceListApp.start(tester);
    app.first.instead = (_) => throw const TransportException('away');
    await app.openSwitcher(tester);
    await app.tap(tester, find.bySemanticsLabel('Remove Games'));
    await app.tap(tester, find.text('On all devices'));
    const late =
        'Could not reach first.example. Your other devices update once it '
        'responds.';
    final container = app.h.host.active!.container;
    expect(container.read(toastsProvider).single.message, late);
    await app.openSwitcher(tester);
    expect(find.text(late), findsOneWidget);
  });

  testWidgets('without a list the switcher and signing out are as before', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester, on: false);
    await app.openSwitcher(tester);
    expect(find.text('Games'), findsNothing);
    await app.tap(tester, find.bySemanticsLabel('Sign out of Second'));
    expect(app.accounts, [firstOrigin]);
    for (final server in app.servers.values) {
      expect(server.asked.where((a) => a.contains('space-list')), isEmpty);
    }
  });
}
