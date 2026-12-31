// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which step a move is at, and by whom, for every answer of the host and of
/// the copy.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/host/providers/host.dart';
import 'package:slimm_app/src/features/move_server/providers/move_step.dart';

import '../../support/made_up_host.dart';
import 'move_server_harness.dart' show importJson, slackJson;

typedef _Json = Map<String, dynamic>;

MoveStepNow _at({
  String? host,
  _Json? import,
  _Json? last,
  MoveWay? pick,
  List<MoveWay> ways = const [MoveWay.host, MoveWay.ownBot, MoveWay.slack],
  bool isTelling = false,
}) => moveStepOf(
  api.DiscordImportOverview.fromJson({
    'names_shown': true,
    'import': import,
    'last_copy': last,
    'held_back': const <Object>[],
    'removal': null,
    'copied': null,
    'gone': const <Object>[],
  }),
  host == null ? null : api.Host.fromJson(exampleHost(host)),
  pick: pick,
  ways: ways,
  isTelling: isTelling,
);

void main() {
  const ours = {'bot_name': 'slim-m importer', 'bot_of_host': true};

  test('every state of the host has its step', () {
    expect(
      {
        for (final state in hostStates)
          state: (_at(host: state).step, _at(host: state).way),
      },
      {
        'nothing': (MoveStage.from, null),
        'link_first': (MoveStage.permission, MoveWay.host),
        'asked': (MoveStage.permission, MoveWay.host),
        'refused': (MoveStage.permission, MoveWay.host),
        'counting': (MoveStage.start, MoveWay.host),
        'counted': (MoveStage.start, MoveWay.host),
        'copying': (MoveStage.copying, MoveWay.host),
        'trouble': (MoveStage.copying, MoveWay.host),
        // The Space itself knows of no copy, such as one that was removed.
        'done_bot_leaves': (MoveStage.permission, MoveWay.host),
        'done': (MoveStage.permission, MoveWay.host),
      },
    );
  });

  test('once the copy runs it tells the step itself', () {
    final running = _at(host: 'copying', import: importJson('running', ours));
    expect((running.step, running.way), (MoveStage.copying, MoveWay.host));
    expect(running.title, 'Copying Harbour');
    final done = importJson('done', ours);
    final here = _at(host: 'done', import: done, last: done);
    expect((here.step, here.way), (MoveStage.here, MoveWay.host));
    final tell = _at(host: 'done', import: done, last: done, isTelling: true);
    expect((tell.step, tell.way), (MoveStage.tell, MoveWay.host));
  });

  test('a bot of the owner and an export take the same steps', () {
    for (final (json, way) in [
      (importJson, MoveWay.ownBot),
      (slackJson, MoveWay.slack),
    ]) {
      MoveStepNow at(String state) {
        final import = (json as Function)(state) as _Json;
        return _at(import: import, last: state == 'done' ? import : null);
      }

      for (final (state, stage) in [
        ('waiting', MoveStage.permission),
        ('ready', MoveStage.start),
        ('running', MoveStage.copying),
        ('paused', MoveStage.copying),
        ('done', MoveStage.here),
      ]) {
        expect((at(state).step, at(state).way), (stage, way), reason: state);
      }
    }
  });

  test('a finished copy of the host is not taken for one of another bot', () {
    final done = importJson('done');
    expect(_at(host: 'done', import: done, last: done).way, MoveWay.ownBot);
  });

  test('a pick leads to its steps until the host has a server', () {
    expect(_at(host: 'nothing', pick: MoveWay.slack).way, MoveWay.slack);
    expect(_at(host: 'refused', pick: MoveWay.ownBot).way, MoveWay.ownBot);
    expect(_at(host: 'counted', pick: MoveWay.slack).way, MoveWay.host);
  });

  test('nobody is asked who has one way only', () {
    final only = _at(ways: const [MoveWay.ownBot]);
    expect((only.step, only.way), (MoveStage.permission, MoveWay.ownBot));
    expect(_at(ways: const []).step, MoveStage.from);
  });

  test('the host is asked only while something may change', () {
    const pace = (trip: Duration(seconds: 2), change: Duration(seconds: 5));
    Duration? wait(String state, {bool isTripOut = false}) => hostWait(
      api.Host.fromJson(exampleHost(state)),
      pace,
      isTripOut: isTripOut,
    );
    expect(wait('nothing'), isNull);
    expect(wait('nothing', isTripOut: true), pace.trip);
    for (final state in ['link_first', 'asked', 'counted', 'copying']) {
      expect(wait(state), pace.change, reason: state);
    }
    expect(wait('done_bot_leaves'), pace.change);
    expect(wait('done'), isNull);
    expect(wait('refused'), isNull);
    expect(hostWait(null, pace, isTripOut: true), isNull);
  });
}
