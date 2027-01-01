// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remember my Spaces" in settings: what it says, and each of its states.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show TransportException;
import 'package:slimm_app/src/features/space_list/widgets/space_list_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'space_list_app_rig.dart';

Finder _toggle(String label) =>
    find.byWidgetPredicate((w) => w is AppToggle && w.semanticLabel == label);

bool _isOn(WidgetTester tester, String label) =>
    tester.widget<AppToggle>(_toggle(label)).value;

const _remember = 'Remember my Spaces';

Future<SpaceListApp> _open(WidgetTester tester, {bool on = true}) async {
  final app = await SpaceListApp.start(tester, on: on);
  await app.show(
    tester,
    const SingleChildScrollView(child: SpaceListSection()),
  );
  return app;
}

void main() {
  testWidgets('off, it says what it is for and writes nothing', (tester) async {
    final app = await _open(tester, on: false);
    expect(_isOn(tester, _remember), isFalse);
    expect(app.first.writes, 0);
    await app.tap(tester, _toggle(_remember));
    expect(
      find.textContaining('We run that server, so we could open'),
      findsOneWidget,
    );
    expect(app.first.writes, 0, reason: 'only the password turns it on');
  });

  testWidgets('on, each Space can be left off and put back', (tester) async {
    final app = await _open(tester);
    expect(_isOn(tester, _remember), isTrue);
    expect(find.text('Games'), findsOneWidget);
    expect(
      find.text('games.example, signed out on this device'),
      findsOneWidget,
    );
    expect(find.text('second.example'), findsOneWidget);
    expect(
      find.textContaining('We run that server, so we could open'),
      findsOneWidget,
    );
    await app.tap(tester, _toggle('Keep Second on the list'));
    expect(app.keeper.leftOut(secondOrigin), isTrue);
    expect(_isOn(tester, 'Keep Second on the list'), isFalse);
    await app.tap(tester, _toggle('Keep Second on the list'));
    expect(app.keeper.leftOut(secondOrigin), isFalse);
  });

  testWidgets(
    'a Space whose server has not answered is not called signed out',
    (tester) async {
      final app = await SpaceListApp.start(tester, answering: false);
      await app.show(
        tester,
        const SingleChildScrollView(child: SpaceListSection()),
      );
      expect(_isOn(tester, 'Keep Second on the list'), isTrue);
      expect(find.textContaining('signed out on this device'), findsOneWidget);
    },
  );

  testWidgets('switching it off deletes the list', (tester) async {
    final app = await _open(tester);
    await app.tap(tester, _toggle(_remember));
    expect(app.first.sealed, isNull);
    expect(_isOn(tester, _remember), isFalse);
    expect([for (final s in app.keeper.offered) s.name], ['Games']);
  });

  testWidgets('a list this device cannot open says so', (tester) async {
    final app = await SpaceListApp.start(tester, on: false);
    app.first
      ..sealed = Uint8List.fromList([1, ...List.filled(200, 0)])
      ..revision = 1;
    await app.show(
      tester,
      const SingleChildScrollView(child: SpaceListSection()),
    );
    expect(find.text('Not opened on this device'), findsOneWidget);
    expect(find.text('Start a new list'), findsOneWidget);
    expect(_isOn(tester, _remember), isTrue);
  });

  testWidgets('a server that failed to delete it leaves it on and says so', (
    tester,
  ) async {
    final app = await _open(tester);
    app.first.instead = (_) => jsonHttpResponse({'error': 'no'}, 500);
    await app.tap(tester, _toggle(_remember));
    expect(_isOn(tester, _remember), isTrue);
    expect(find.textContaining('Could not delete the list'), findsOneWidget);
  });

  testWidgets('away, it is not called up to date', (tester) async {
    final app = await _open(tester);
    app.first.instead = (_) => throw const TransportException('away');
    await app.tap(tester, _toggle('Keep Second on the list'));
    expect(
      find.text(
        'Could not reach first.example. Your other devices update once it '
        'responds.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('no longer kept there, it says so and can be switched off', (
    tester,
  ) async {
    final app = await _open(tester);
    app.first.instead = (_) => jsonHttpResponse({'error': 'not found'}, 404);
    await app.run(tester, app.keeper.sync);
    await app.settle(tester);
    const plain =
        'first.example no longer keeps lists of Spaces. You can switch this '
        'off.';
    expect(find.text(plain), findsOneWidget);
    expect(find.textContaining('Could not reach'), findsNothing);
    await app.tap(tester, _toggle(_remember));
    expect(app.keeper.saved.on, isFalse);
    expect(find.text(plain), findsNothing);
    expect([for (final s in app.keeper.offered) s.name], ['Games']);
  });

  testWidgets('it is the same switch in any other Space', (tester) async {
    final app = await SpaceListApp.start(tester);
    await app.run(tester, () => app.h.host.switchTo(secondOrigin));
    await app.show(
      tester,
      const SingleChildScrollView(child: SpaceListSection()),
    );
    expect(_isOn(tester, _remember), isTrue);
    expect(find.text('Games'), findsOneWidget);
    expect(app.servers[secondOrigin]!.asked, isEmpty);
  });

  testWidgets('without an account there it says so and shows the way', (
    tester,
  ) async {
    final app = await SpaceListApp.start(tester, on: false);
    await app.run(tester, () => app.h.host.signOut(firstOrigin));
    await app.show(
      tester,
      const SingleChildScrollView(child: SpaceListSection()),
    );
    expect(
      find.text('Needs an account in the official Space, first.example.'),
      findsOneWidget,
    );
    expect(app.servers[secondOrigin]!.asked, isEmpty);
    await app.tap(tester, find.bySemanticsLabel('Sign in to first.example'));
    final container = app.h.host.active!.container;
    expect(container.read(chosenServerProvider), Uri.parse(firstOrigin));
    expect(app.first.asked, isEmpty, reason: 'nobody is joined by a tap');
  });

  testWidgets('a server that keeps no lists shows no setting', (tester) async {
    final app = await SpaceListApp.start(tester, on: false);
    app.first.instead = (_) => jsonHttpResponse({'error': 'not found'}, 404);
    await app.show(
      tester,
      const SingleChildScrollView(child: SpaceListSection()),
    );
    expect(find.text(_remember), findsNothing);
  });
}
