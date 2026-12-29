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
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_join_bar.dart'
    show voiceRosterTitle;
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
        voiceRosterClockProvider.overrideWithValue(() => clock),
        voiceRosterSocketLiveProvider.overrideWith(
          (ref) => ref.watch(_socketLive),
        ),
      ],
    );
    addTearDown(container.dispose);
    sub = container.listen(rosterUnderTest('v1'), (_, _) {});
  }

  int calls = 0;
  DateTime clock = DateTime(2026, 11, 30);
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

  test('a short hide keeps the list on screen and refreshes it', () {
    fakeAsync((async) {
      final gate = Completer<http.Response>();
      final rig = _Rig((call) {
        if (call == 1) return Future.value(_who(['ann']));
        return gate.future;
      });
      async.flushMicrotasks();

      rig.lifecycle(AppLifecycleState.hidden);
      rig.clock = rig.clock.add(const Duration(seconds: 3));
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();

      expect(rig.calls, 2, reason: 'resume still fetches at once');
      expect(rig.names, ['ann']);
      expect(rig.roster.isLoading, isFalse, reason: 'not stale after 3 s');
      gate.complete(_who(['bo']));
      async.flushMicrotasks();
      expect(rig.names, ['bo']);
      rig.sub.close();
    });
  });

  test('a long hide shows loading, never the error, until the answer', () {
    fakeAsync((async) {
      final gate = Completer<http.Response>();
      final rig = _Rig((call) {
        if (call == 1) return Future.value(_who(['ann']));
        return gate.future;
      });
      async.flushMicrotasks();

      rig.lifecycle(AppLifecycleState.hidden);
      rig.clock = rig.clock.add(const Duration(minutes: 3));
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();

      expect(rig.roster.isLoading, isTrue);
      expect(rig.roster.hasError, isFalse);
      gate.complete(_who(['bo']));
      async.flushMicrotasks();
      expect(rig.roster.isLoading, isFalse);
      expect(rig.names, ['bo']);
      rig.sub.close();
    });
  });

  test('a long hide then a failed fetch and a failed retry show the error', () {
    fakeAsync((async) {
      final rig = _Rig((call) async {
        if (call == 1) return _who(['ann', 'bo']);
        return http.Response('{"error":"down"}', 503);
      });
      async.flushMicrotasks();

      rig.lifecycle(AppLifecycleState.hidden);
      rig.clock = rig.clock.add(const Duration(minutes: 3));
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(rig.calls, 2, reason: 'resume fetches at once');
      expect(rig.roster.hasError, isFalse, reason: 'one failure is a blip');
      expect(rig.names, ['ann', 'bo']);

      async.elapse(voiceRosterStaleRetry);
      expect(rig.calls, 3, reason: 'quick retry, not the 60 s backstop');
      expect(rig.roster.hasError, isTrue);
      expect(rig.names, isEmpty, reason: 'ghosts must not stay on screen');
      rig.sub.close();
    });
  });

  test('after a failed resume fetch a retry that succeeds is current', () {
    fakeAsync((async) {
      var up = false;
      final rig = _Rig((call) async {
        if (call == 1 || up) return _who(['ann']);
        return http.Response('{"error":"down"}', 503);
      });
      async.flushMicrotasks();
      rig.lifecycle(AppLifecycleState.hidden);
      rig.clock = rig.clock.add(const Duration(minutes: 1));
      rig.lifecycle(AppLifecycleState.resumed);
      async.flushMicrotasks();

      up = true;
      async.elapse(voiceRosterStaleRetry);
      expect(rig.calls, 3);
      expect(rig.roster.hasError, isFalse);
      expect(rig.roster.isLoading, isFalse);
      expect(rig.names, ['ann']);
      rig.sub.close();
    });
  });

  test(
    'a socket reconnect marks the roster stale, failing shows the error',
    () {
      fakeAsync((async) {
        final rig = _Rig((call) async {
          if (call == 1) return _who(['ann']);
          return http.Response('{"error":"down"}', 503);
        });
        async.flushMicrotasks();

        rig.container.read(syncResyncProvider.notifier).state++;
        async.flushMicrotasks();
        expect(rig.calls, 2);
        expect(rig.roster.isLoading, isTrue);
        expect(rig.names, ['ann']);

        async.elapse(voiceRosterStaleRetry);
        expect(rig.roster.hasError, isTrue);
        expect(rig.names, isEmpty);
        rig.sub.close();
      });
    },
  );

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

  test('a socket that changed during an ask leaves no timer behind', () {
    fakeAsync((async) {
      late final _Rig rig;
      rig = _Rig((_) async {
        rig.container.read(_socketLive.notifier).state = false;
        return _who(['ann']);
      });
      async.flushMicrotasks();
      expect(rig.names, ['ann']);
      final asked = rig.calls;

      rig.container.dispose();
      async.elapse(voiceRosterLiveInterval * 2);
      expect(rig.calls, asked, reason: 'nobody looks at the call any more');
    });
  });

  test('a refreshing roster keeps its names and never says unknown', () {
    final stale = const AsyncLoading<List<api.VoiceRosterParticipant>>()
        .copyWithPrevious(
          const AsyncData([
            api.VoiceRosterParticipant(userId: 'ann', displayName: 'Ann'),
          ]),
        );
    expect(voiceRosterTitle(stale), 'Ann is here');
    expect(
      voiceRosterTitle(const AsyncLoading()),
      voiceRosterUnknownLine,
      reason: 'a cold start still has nothing to say',
    );
  });
}

/// The roster as a screen reads it.
ProviderListenable<AsyncValue<List<api.VoiceRosterParticipant>>>
rosterUnderTest(String id) => currentVoiceRosterProvider(id);
