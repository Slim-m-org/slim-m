// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the app reads from the examples that this repository's server and the
/// host test against as well.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

final Map<String, dynamic> _states = (jsonDecode(
  File('../../../crates/slimm-server/tests/fixtures/host_line.json')
      .readAsStringSync(),
) as Map<String, dynamic>)['states'] as Map<String, dynamic>;

Map<String, dynamic> _example(String name) => {
      ..._states[name] as Map<String, dynamic>,
      'reset': null,
      'is_away': false,
    };

void main() {
  test('each example is read', () {
    for (final name in _states.keys) {
      final host = Host.fromJson(_example(name));
      expect(host.botName, 'slim-m importer', reason: name);
      expect(host.isBotOffered, isTrue, reason: name);
    }
    final counted = Host.fromJson(_example('counted'));
    expect(counted.move?.state, HostMoveState.chosen);
    expect(counted.move?.counts?.hiddenChannels, 2);
    expect(counted.move?.hasTooManyFiles, isFalse);
    expect(counted.move?.canOptimizeFiles, isTrue);
    expect(Host.fromJson(_example('copying')).move?.canOptimizeFiles, isFalse);
    expect(counted.trip, (purpose: HostTripFor.bring, end: HostTripEnd.ok));
    expect(counted.cameAs, 'maya');
    final trouble = Host.fromJson(_example('trouble')).move!;
    expect(trouble.trouble, HostTrouble.diskFull);
    expect(trouble.hasTooManyFiles, isTrue);
    final done = Host.fromJson(_example('done'));
    expect(done.move?.leftAt, 1767103440000);
    expect(done.wayBack?.opensPage, isFalse);
    expect(done.notes, [HostNote.closing]);
  });

  test('an unknown word leaves out what it is about, and nothing else', () {
    final host = Host.fromJson({
      ..._example('counted'),
      'move': {'state': 'dreaming', 'server': 'Harbour Hikers'},
      'trip': {'for': 'bring', 'said': 'rained_off'},
      'notes': ['a_new_word'],
    });
    expect(host.move, isNull);
    expect(host.trip, isNull);
    expect(host.cameAs, 'maya');
    expect(HostTrouble.parse('a_new_word'), HostTrouble.other);
  });

  test('a host that is away leaves everything out', () {
    final host = Host.fromJson({'is_away': true, 'notes': null, 'bot': null});
    expect(host.isAway, isTrue);
    expect(host.isBotOffered, isFalse);
  });

  test('each wish is sent as the server reads it', () async {
    final sent = <String>[];
    final api = testApi((request) async {
      sent.add('${request.method} ${request.url.path} ${request.body}');
      return http.Response(
        jsonEncode({..._example('nothing'), 'url': 'https://host.example/x'}),
        200,
      );
    });
    await api.openHostPage(password: 'p', code: '1');
    await api.startHostTrip(HostTripFor.wayBack);
    await api.startHostTrip(HostTripFor.post, text: 'Hi');
    await api.chooseHostServer('5000');
    await api.letHostServerGo();
    await api.askDiscordOwner();
    await api.startHostCopy(HostFiles.newest);
    await api.startHostCopy(HostFiles.all, optimizeFiles: true);
    await api.answerHostPerson(isMe: true);
    await api.removeHostWayBack(password: 'p');
    await api.lookHostAgain();
    await api.answerHostReset(isMe: false);
    expect(sent, [
      'POST /host/page {"password":"p","code":"1"}',
      'POST /host/trip {"for":"way_back"}',
      'POST /host/trip {"for":"post","text":"Hi"}',
      'POST /host/server {"guild":"5000"}',
      'DELETE /host/server ',
      'POST /host/ask ',
      'POST /host/start {"files":"newest"}',
      'POST /host/start {"files":"all","optimize_files":true}',
      'POST /host/me {"is_me":true}',
      'DELETE /host/me {"password":"p"}',
      'POST /host/look ',
      'POST /host/reset {"is_me":false}',
    ]);
  });
}
