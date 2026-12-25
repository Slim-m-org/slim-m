// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the owner reads once a copy is done, and how it reaches them wherever
/// they are in the app.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_steps.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

api.DiscordImport _import(
  String state, [
  Map<String, dynamic> more = const {},
]) => api.DiscordImport.fromJson(
  jsonDecode(jsonEncode(importJson(state, more))) as Map<String, dynamic>,
);

void main() {
  testWidgets('a finished copy hands the owner an invite to paste', (
    tester,
  ) async {
    final pasted = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          pasted.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final world = await pumpMoveServer(
      tester,
      (world) => world
        ..import = importJson('done')
        ..copied = copiedJson()
        ..onWriteAnswer = (call) => call == 'POST /invites'
            ? jsonHttpResponse({
                'code': 'abc234',
                'max_uses': null,
                'uses': 0,
                'expires_at': 9,
                'created_at': 1,
                'revoked': false,
                'usable': true,
              })
            : null,
    );
    expect(find.text('Your server is here'), findsOneWidget);
    await tester.tap(find.text('Write the invite'));
    await settle(tester);
    expect(world.writes.single.$1, 'POST /invites');
    expect(world.writes.single.$2.containsKey('max_uses'), isFalse);
    await tester.tap(find.bySemanticsLabel('Copy the invite for Discord'));
    await settle(tester);
    expect(pasted.single, contains('/invite/abc234'));
    expect(pasted.single, contains('ask me for a claim code'));
  });

  testWidgets('a copy that was stopped does not say that all is here', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world.import = importJson('cancelled'),
    );
    expect(find.text('Your server is here'), findsNothing);
  });

  test('the owner is told of the end and of a pause that waits for them', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1000);
    MoveServerNews? told(
      String state, [
      Map<String, dynamic> more = const {},
    ]) => newsOf(_import(state, more), now: now);
    expect(told('done', {'finished_at': 1})?.isGood, isTrue);
    expect(told('paused', {'problem': 'No room.'})?.isGood, isFalse);
    expect(told('paused'), isNull, reason: 'they paused it themselves');
    expect(told('running'), isNull);
    expect(
      newsOf(
        _import('done', {'finished_at': 1}),
        now: now.add(const Duration(days: 8)),
      ),
      isNull,
    );
  });

  test(
    'every phase has its step, and the bar only grows from one to the next',
    () {
      final none = {...progressJson, 'channels': 0, 'messages': 0};
      final way = [
        _import('running', {'phase': 'structure', 'progress': none}),
        _import('running', {'phase': 'structure'}),
        _import('running', {'phase': 'people'}),
        _import('running'),
        _import('running', {'phase': 'finishing'}),
        _import('running', {
          'phase': 'finishing',
          'progress': {...progressJson, 'files_waiting': 0},
        }),
      ];
      expect(way.map(stepOf), MoveStep.values);
      final shares = way.map(wholeShare).toList();
      expect(shares, [...shares]..sort());
      final noFiles = _import('running', {
        'phase': 'finishing',
        'options': {'files': false},
      });
      expect(stepOf(noFiles), MoveStep.check);
      expect(stepsOf(noFiles), isNot(contains(MoveStep.files)));
    },
  );
}
