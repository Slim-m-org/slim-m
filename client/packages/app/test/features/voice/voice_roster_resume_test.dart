// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A roster that may have missed events (resume, reconnect) is never shown as
/// current, and one hung request cannot freeze it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const _requestTimeout = Duration(seconds: 8);

final _socketLive = StateProvider<bool>((ref) => true);

class _Rig {
  _Rig(Future<http.Response> Function(int call) answer) {
    final apiClient = api.SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: api.SessionStore(tokens: _tokens),
      httpClient: MockClient((_) => answer(++calls)),
    );
    addTearDown(apiClient.close);
    container = ProviderContainer(
      overrides: [
        apiProvider.overrideWithValue(apiClient),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        voiceRosterSocketLiveProvider.overrideWith(
          (ref) => ref.watch(_socketLive),
        ),
      ],
    );
    addTearDown(container.dispose);
    sub = container.listen(rosterUnderTest('v1'), (_, _) {});
  }

  int calls = 0;
  late final ProviderContainer container;
  late final ProviderSubscription<Object?> sub;

  AsyncValue<List<api.VoiceRosterParticipant>> get roster =>
      container.read(rosterUnderTest('v1'));

  List<String> get names =>
      roster.valueOrNull?.map((p) => p.userId).toList() ?? const [];

  void lifecycle(AppLifecycleState state) => container
      .read(appLifecycleProvider.notifier)
      .didChangeAppLifecycleState(state);
}

http.Response _who(List<String> ids) => http.Response(
  jsonEncode({
    'participants': [
      for (final id in ids) {'user_id': id, 'display_name': id},
    ],
  }),
  200,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a failed fetch after resume does not leave the old list as current',
    () {
      fakeAsync((async) {
        final rig = _Rig((call) async {
          if (call == 1) return _who(['ann', 'bo']);
          return http.Response('{"error":"down"}', 503);
        });
        async.flushMicrotasks();
        expect(rig.names, ['ann', 'bo']);

        rig.lifecycle(AppLifecycleState.hidden);
        async.elapse(const Duration(minutes: 3));
        rig.lifecycle(AppLifecycleState.resumed);
        async.flushMicrotasks();

        expect(rig.calls, 2, reason: 'resume fetches at once');
        expect(rig.names, isEmpty, reason: 'ghosts must not stay on screen');
        expect(rig.roster.hasValue, isFalse, reason: 'unknown, not "nobody"');
        rig.sub.close();
      });
    },
  );

  test('after a failed resume fetch the retry comes within 2 seconds', () {
    fakeAsync((async) {
      var up = false;
      final rig = _Rig((call) async {
        if (call == 1 || up) return _who(['ann']);
        return http.Response('{"error":"down"}', 503);
      });
      async.flushMicrotasks();
      rig.lifecycle(AppLifecycleState.hidden);
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(rig.calls, 2);

      up = true;
      async.elapse(const Duration(seconds: 2));
      expect(rig.calls, 3, reason: 'one quick retry, not the 60 s backstop');
      expect(rig.names, ['ann'], reason: 'a success makes it current again');
      rig.sub.close();
    });
  });

  test('a missed event is reconciled by the resume fetch', () {
    fakeAsync((async) {
      final rig = _Rig((call) async => _who(call == 1 ? ['ann'] : ['bo']));
      async.flushMicrotasks();
      expect(rig.names, ['ann']);

      rig.lifecycle(AppLifecycleState.hidden);
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(rig.names, ['bo']);
      rig.sub.close();
    });
  });

  test('a socket reconnect marks the roster stale and refetches', () {
    fakeAsync((async) {
      final rig = _Rig((call) async {
        if (call == 1) return _who(['ann']);
        return http.Response('{"error":"down"}', 503);
      });
      async.flushMicrotasks();
      expect(rig.names, ['ann']);

      rig.container.read(syncResyncProvider.notifier).state++;
      async.flushMicrotasks();
      expect(rig.calls, 2);
      expect(rig.names, isEmpty);
      rig.sub.close();
    });
  });

  test('a hung request times out and the poll recovers', () {
    fakeAsync((async) {
      final rig = _Rig((call) {
        if (call == 1) return Completer<http.Response>().future;
        return Future.value(_who(['ann']));
      });
      async.flushMicrotasks();
      expect(rig.calls, 1);
      expect(rig.roster.hasValue, isFalse);

      async.elapse(_requestTimeout + voiceRosterPollInterval);
      expect(rig.calls, greaterThan(1), reason: 'the stuck request let go');
      expect(rig.names, ['ann']);
      rig.sub.close();
    });
  });

  test('losing the socket speeds the backstop up from 60 s to 15 s', () {
    fakeAsync((async) {
      final rig = _Rig((call) async => _who(['ann']));
      async.flushMicrotasks();
      expect(rig.calls, 1);

      rig.container.read(_socketLive.notifier).state = false;
      async.elapse(voiceRosterPollInterval);
      expect(rig.calls, 2);
      rig.sub.close();
    });
  });
}

/// The roster as a screen reads it.
ProviderListenable<AsyncValue<List<api.VoiceRosterParticipant>>>
rosterUnderTest(String id) => currentVoiceRosterProvider(id);
