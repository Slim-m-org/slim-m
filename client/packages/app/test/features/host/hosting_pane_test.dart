// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the owner settles with the host: the page about the plan, and the way
/// back in after a lost password.
library;

import 'package:flutter/material.dart' show EditableText, Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/host/screens/hosting_screen.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/made_up_host.dart';
import '../move_server/move_server_harness.dart';

const _page = 'https://start.example/in#word=made-up-word';

Future<MoveWorld> _pump(
  WidgetTester tester,
  void Function(MoveWorld world) arrange, {
  bool isPhoneApp = false,
}) => pumpMoveServer(
  tester,
  arrange,
  isPhoneApp: isPhoneApp,
  pane: const HostingPane(),
);

Future<void> _tap(WidgetTester tester, Finder what) async {
  await tester.tap(what);
  await settle(tester);
}

void main() {
  testWidgets('the page about the plan needs the password', (tester) async {
    final world = await _pump(
      tester,
      (world) => world
        ..host = exampleHost('nothing')
        ..onWriteAnswer = (call) => call == 'POST /host/page'
            ? jsonHttpResponse({'url': _page, 'seconds': 60})
            : null,
    );
    await _tap(tester, find.text('Open'));
    expect(world.opened, isEmpty);
    await tester.enterText(find.bySemanticsLabel('Your password'), 'secret');
    await settle(tester);
    await _tap(tester, find.text('Open the page'));
    expectWrite(world, 'POST /host/page', {'password': 'secret'});
    expect(world.opened, [Uri.parse(_page)]);
  });

  testWidgets('with a second step it asks for a code too', (tester) async {
    final world = await _pump(
      tester,
      (world) => world
        ..host = exampleHost('nothing')
        ..hasSecondStep = true
        ..onWriteAnswer = (call) => jsonHttpResponse({'url': _page}),
    );
    await _tap(tester, find.text('Open'));
    await tester.enterText(find.bySemanticsLabel('Your password'), 'secret');
    await tester.enterText(find.bySubtype<EditableText>().last, '123456');
    await settle(tester);
    await _tap(tester, find.text('Open the page'));
    expectWrite(world, 'POST /host/page', {
      'password': 'secret',
      'code': '123456',
    });
  });

  testWidgets('the app of a phone only says where to go', (tester) async {
    await _pump(
      tester,
      (world) => world.host = exampleHost('done'),
      isPhoneApp: true,
    );
    expect(find.text('Closing and moving out'), findsOneWidget);
    expect(find.text('Open this Space in a browser.'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
    expect(find.textContaining(RegExp('[Pp]lan')), findsNothing);
  });

  testWidgets('Discord becomes the way back, and can be removed', (
    tester,
  ) async {
    final world = await _pump(
      tester,
      (world) => world
        ..host = exampleHost('nothing')
        ..onWriteAnswer = (call) {
          if (call != 'POST /host/trip') return null;
          world.host = exampleHost('nothing', {
            'came': {'name': 'maya'},
          });
          return jsonHttpResponse({'url': 'https://discord.example/x'});
        }
        ..onWrite = (call) => world.host = exampleHost(
          call.startsWith('POST') ? 'copying' : 'nothing',
        ),
    );
    expect(find.text('No way to recover your account yet.'), findsOneWidget);
    await _tap(tester, find.text('Connect Discord'));
    expectWrite(world, 'POST /host/trip', {'for': 'way_back'});
    await _tap(tester, find.text('Yes, that is me'));
    expect(find.textContaining('Discord sign-in is on since'), findsOneWidget);
    await _tap(tester, find.text('Remove'));
    await tester.enterText(find.bySemanticsLabel('Your password'), 'secret');
    await settle(tester);
    await _tap(tester, find.text('Remove').last);
    expectWrite(world, 'DELETE /host/me', {'password': 'secret'}, of: 3);
    expect(find.text('Connect Discord'), findsOneWidget);
  });

  testWidgets('a wrong password stays in the sheet', (tester) async {
    await _pump(
      tester,
      (world) => world
        ..host = exampleHost('done')
        ..refusal = (403, 'password is not correct'),
    );
    await _tap(tester, find.text('Remove'));
    await tester.enterText(find.bySemanticsLabel('Your password'), 'wrong');
    await settle(tester);
    await _tap(tester, find.text('Remove').last);
    expect(find.text('That password is not correct.'), findsOneWidget);
  });

  testWidgets('words the owner has to know are said, unknown ones are not', (
    tester,
  ) async {
    await _pump(
      tester,
      (world) => world.host = exampleHost('nothing', {
        'notes': ['closing', 'something_new'],
      }),
    );
    expect(find.text('This Space is closing.'), findsOneWidget);
    expect(find.textContaining('something_new'), findsNothing);
  });

  testWidgets('without a host there is nothing to settle', (tester) async {
    await _pump(tester, (world) => world.capabilities = const []);
    expect(find.text('Nobody else hosts this Space.'), findsOneWidget);
    expect(find.bySubtype<Text>(), findsOneWidget);
  });
}
