// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A rail full of voice channels at waking: each roster is asked for once, a
/// few at a time, and the channel whose page is open goes first.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/mounted_channels.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_settling.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

class _Rig {
  _Rig(this.async) {
    client = testApi((request) async {
      asked.add(request.url.pathSegments[1]);
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
      return http.Response('{"participants":[]}', 200);
    }, session: api.SessionStore(tokens: _tokens));
    container = ProviderContainer(
      overrides: [
        apiProvider.overrideWithValue(client),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        voiceRosterSocketLiveProvider.overrideWithValue(true),
      ],
    );
  }

  final FakeAsync async;
  final asked = <String>[];
  final gates = <Completer<void>>[];
  late final api.SlimmApi client;
  late final ProviderContainer container;

  SyncSettling get settling => container.read(syncSettlingProvider.notifier);

  void show(int channels) {
    for (var i = 0; i < channels; i++) {
      container.listen(voiceRosterProvider('v$i'), (_, _) {});
    }
    async.flushMicrotasks();
  }

  void openPage(String channelId) {
    container.read(openVoiceChannelsProvider).register(channelId);
    async.flushMicrotasks();
  }

  void answerAll() {
    for (var i = 0; i < gates.length; i++) {
      if (!gates[i].isCompleted) gates[i].complete();
      async.flushMicrotasks();
    }
  }

  void goLive() {
    container.read(syncResyncProvider.notifier).state++;
    settling.end();
    async.flushMicrotasks();
  }
}

void _run(void Function(_Rig rig) body) => fakeAsync((async) {
  final rig = _Rig(async);
  body(rig);
  rig.container.dispose();
  rig.client.close();
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('rosters nobody has open are read a few at a time, each once', () {
    _run((rig) {
      rig.show(10);
      expect(rig.asked, hasLength(voiceRosterReadsAtOnce));
      rig.answerAll();
      expect(rig.asked, unorderedEquals([for (var i = 0; i < 10; i++) 'v$i']));
    });
  });

  test('while connecting they wait, and going live reads each once', () {
    _run((rig) {
      rig.settling.begin();
      rig.show(6);
      expect(rig.asked, isEmpty);
      rig
        ..goLive()
        ..answerAll();
      expect(rig.asked, unorderedEquals([for (var i = 0; i < 6; i++) 'v$i']));
    });
  });

  test('a connect that takes long does not keep them waiting', () {
    _run((rig) {
      rig.settling.begin();
      rig.show(2);
      rig.async.elapse(syncSettleLimit);
      expect(rig.asked, ['v0', 'v1']);
      rig.answerAll();
    });
  });

  test('the open channel does not wait for the connection', () {
    _run((rig) {
      rig.settling.begin();
      rig
        ..openPage('v1')
        ..show(3);
      expect(rig.asked, ['v1']);
      rig.openPage('v2');
      expect(rig.asked, ['v1', 'v2']);
      rig.answerAll();
    });
  });

  test('a channel opened while its roster is queued goes ahead', () {
    _run((rig) {
      rig.show(10);
      expect(rig.asked, isNot(contains('v9')));
      rig.openPage('v9');
      expect(rig.asked.last, 'v9');
      rig.answerAll();
      expect(rig.asked, unorderedEquals([for (var i = 0; i < 10; i++) 'v$i']));
    });
  });
}
