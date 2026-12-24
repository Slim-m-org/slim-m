// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Roles held back and the names of copied people, against made-up answers.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

void main() {
  testWidgets('a role held back is given after a question', (tester) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('done')
        ..heldBack = [
          {
            'user_id': 'u1',
            'role_ids': ['r1', 'gone'],
          },
        ];
    });
    expect(find.text('Helpers'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Give Helpers to Ana'));
    await settle(tester);
    expect(world.writes, isEmpty);
    world.onWrite = (_) => world.heldBack = [];
    await tester.tap(find.text('Give role').last);
    await settle(tester);
    expect(world.writes.single.$1, contains('r1'));
    expect(find.text('Roles held back'), findsNothing);
  });

  testWidgets('a refused change of names puts the switch back', (tester) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('done')
        ..copied = copiedJson()
        ..refusal = (500, 'no');
    });
    final names = find.bySemanticsLabel(
      'Show names of people who have not joined',
    );
    await tester.tap(names);
    await settle(tester);
    expectWrite(world, 'PUT /discord-import/names', {'shown': false});
    expect(find.text('Could not change the names.'), findsOneWidget);
    expect(tester.getSemantics(names), isSemantics(isToggled: true));
  });

  testWidgets('all roles held back are given after one question', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('done')
        ..heldBack = [
          for (final id in ['u1', 'u2'])
            {
              'user_id': id,
              'role_ids': ['r1'],
            },
        ];
    });
    await tester.tap(find.text('Give back to all'));
    await settle(tester);
    expect(find.textContaining('Helpers to 2 members.'), findsOneWidget);
    expect(world.writes, isEmpty);
    world.onWriteAnswer = (call) =>
        call.contains('u1') ? jsonHttpResponse({'error': 'no'}, 403) : null;
    world.onWrite = (_) => world.heldBack = [world.heldBack.first];
    await tester.tap(find.text('Give back to all').last);
    await settle(tester);
    expect(
      [for (final (call, _) in world.writes) call],
      ['PUT /members/u1/roles/r1', 'PUT /members/u2/roles/r1'],
    );
    expect(
      find.text('Gave 1 of 2. The others are still listed.'),
      findsOneWidget,
    );
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('Ben'), findsNothing);
  });

  testWidgets('giving back every role is confirmed in one line', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('done')
        ..heldBack = [
          for (final id in ['u1', 'u2'])
            {
              'user_id': id,
              'role_ids': ['r1'],
            },
        ];
    });
    await tester.tap(find.text('Give back to all'));
    await settle(tester);
    world.onWrite = (_) => world.heldBack = [];
    await tester.tap(find.text('Give back to all').last);
    await settle(tester);
    expect(find.text('2 roles given back.'), findsOneWidget);
    expect(find.text('Ana'), findsNothing);
  });

  testWidgets('two roles of one name are added up in the question', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('done')
        ..heldBack = [
          {
            'user_id': 'u1',
            'role_ids': ['r1', 'r2'],
          },
          {
            'user_id': 'u2',
            'role_ids': ['r2'],
          },
        ];
    });
    await tester.tap(find.text('Give back to all'));
    await settle(tester);
    expect(find.textContaining('Helpers to 2 members. They'), findsOneWidget);
  });

  testWidgets('a removal that found only used channels says they stayed', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world.removal = {
        ...removalJson(finishedAt: 9),
        for (final what in ['messages', 'channels', 'roles', 'emoji', 'people'])
          what: 0,
      },
    );
    expect(find.text('All that was left stayed'), findsOneWidget);
    expect(find.textContaining('because members use them'), findsOneWidget);
    expect(find.text('The copy is gone'), findsNothing);
    expect(find.textContaining('0 messages'), findsNothing);
  });
}
