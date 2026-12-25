// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What signing out says to the server: upload sessions go before the token
/// does, and a server whose key changed is never asked anything.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/auth/providers/pending_sign_outs.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart'
    show DevicePushKeys, devicePushKeyHandle;
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart' show fakeBaseUrl;
import 'package:slimm_app/src/features/auth/providers/server_identity_hold.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../voice/voice_controller_harness.dart';

const _tokens = api.TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _NoopPush extends PushController {
  _NoopPush(super.ref);

  @override
  Future<void> register() async {}
}

class _NeverStops extends NoopSyncController {
  _NeverStops(super.ref);

  @override
  Future<void> stop() => Completer<void>().future;
}

/// Answers nothing, and keeps each request so its abort trigger can be read.
class _Unanswering extends http.BaseClient {
  final sent = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent.add(request);
    return Completer<http.StreamedResponse>().future;
  }
}

class _Mismatched extends ServerIdentityChange {
  _Mismatched([this.about]);

  final Uri? about;

  @override
  Future<IdentityMismatch?> build() async =>
      IdentityMismatch(null, about: about);
}

class _Answering extends ServerIdentityChange {
  _Answering(this.answer);

  final Future<IdentityMismatch?> answer;

  @override
  Future<IdentityMismatch?> build() => answer;
}

({
  ProviderContainer container,
  List<String> calls,
  api.SessionStore session,
  InMemoryKeyStore keys,
})
_rig({
  bool mismatched = false,
  Uri? mismatchedAt,
  Duration reply = Duration.zero,
  Future<IdentityMismatch?>? answering,
  http.Response Function()? answer,
}) {
  final calls = <String>[];
  final session = api.SessionStore(tokens: _tokens);
  final keys = InMemoryKeyStore();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(keys),
      sessionProvider.overrideWithValue(session),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      pushControllerProvider.overrideWith((ref) => _NoopPush(ref)),
      storeProvider.overrideWith((ref) async => throw StateError('n/a')),
      if (mismatched || mismatchedAt != null)
        serverIdentityChangeProvider.overrideWith(
          () => _Mismatched(mismatchedAt),
        ),
      if (answering != null) ...[
        serverIdentityChangeProvider.overrideWith(() => _Answering(answering)),
        apiProvider.overrideWith((ref) {
          final gate = ref.read(serverIdentityGateProvider).forClient();
          final client = api.SlimmApi(
            baseUrl: fakeBaseUrl,
            session: ref.watch(sessionProvider),
            httpClient: MockClient((request) async {
              calls.add('${request.method} ${request.url.path}');
              return http.Response('', 204);
            }),
            trustGate: gate,
          );
          ref.onDispose(client.close);
          return client;
        }),
      ] else
        mockApiOverride((request) async {
          calls.add('${request.method} ${request.url.path}');
          await Future<void>.delayed(reply);
          return answer?.call() ?? http.Response('', 204);
        }),
      channelJoinMutedProvider.overrideWithValue((_) async => false),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, calls: calls, session: session, keys: keys);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('open upload sessions are discarded before the logout', () async {
    final rig = _rig();
    rig.container
        .read(apiProvider)
        .link
        .uploadLedger
        .opened('01a29cb2-1d51-7e39-a4c8-9c4084af3a6d');

    await signOutVia(rig.container.read);

    await pumpEventQueue();
    final discard = rig.calls.indexWhere((c) => c.startsWith('DELETE /attach'));
    final logout = rig.calls.indexOf('POST /auth/logout');
    expect(discard, isNonNegative);
    expect(logout, greaterThan(discard));
  });

  test('Sign Out is the person\'s own end though the server says first that it '
      'is over', () async {
    final rig = _rig(
      answer: () => http.Response(
        '{"error":"invalid credentials","code":"session_signed_out"}',
        401,
      ),
    );
    final ends = <api.SessionEnd?>[];
    final watch = rig.session.changes.listen(
      (_) => ends.add(rig.session.lastEnd),
    );
    addTearDown(watch.cancel);

    await signOutVia(rig.container.read);
    await pumpEventQueue();
    expect(ends.toSet(), {api.SessionEnd.byUser});

    rig.session
      ..set(_tokens)
      ..clear(end: api.SessionEnd.expired);
    expect(rig.session.lastEnd, api.SessionEnd.expired);
  });

  test(
    'a server whose key changed is not asked, and the session goes',
    () async {
      final rig = _rig(mismatched: true);
      await rig.container.read(serverIdentityChangeProvider.future);

      await signOutVia(rig.container.read).timeout(const Duration(seconds: 5));

      await pumpEventQueue();

      expect(rig.calls, isEmpty);
      expect(rig.session.tokens, isNull);
    },
  );

  test(
    "the previous Space's changed key does not keep the next one untold",
    () async {
      final rig = _rig(
        mismatchedAt: Uri.parse('https://previous.example'),
        // Long enough for the watch on a mismatch to look more than once.
        reply: const Duration(milliseconds: 300),
      );
      await rig.container.read(serverIdentityChangeProvider.future);

      await signOutVia(rig.container.read).timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(rig.calls, contains('POST /auth/logout'));
    },
  );

  test('a server whose key changed still loses this device push key', () async {
    final rig = _rig(mismatched: true);
    await rig.container.read(serverIdentityChangeProvider.future);
    await DevicePushKeys(rig.keys).publicKeyBase64();

    await signOutVia(rig.container.read).timeout(const Duration(seconds: 5));

    expect(await rig.keys.read(devicePushKeyHandle), isNull);
  });

  test('a key found changed while the calls wait ends the sign-out', () async {
    final answer = Completer<IdentityMismatch?>();
    final rig = _rig(answering: answer.future);
    final done = signOutVia(rig.container.read);
    await pumpEventQueue();

    answer.complete(const IdentityMismatch(null));

    await done.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(rig.calls, isEmpty);
    expect(rig.session.tokens, isNull);
  });

  group('a network that answers nothing', () {
    late List<String> calls;
    late Completer<http.Response> logout;

    ProviderContainer silent({WebSessionMode mode = WebSessionMode.native}) {
      calls = [];
      logout = Completer();
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          webSessionModeProvider.overrideWithValue(mode),
          serverUrlProvider.overrideWithValue(fakeBaseUrl),
          syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
          pushControllerProvider.overrideWith((ref) => _NoopPush(ref)),
          storeProvider.overrideWith((ref) async => throw StateError('n/a')),
          mockApiOverride((request) {
            calls.add('${request.method} ${request.url.path}');
            return request.url.path == '/auth/logout'
                ? logout.future
                : Completer<http.Response>().future;
          }),
          channelJoinMutedProvider.overrideWithValue((_) async => false),
          voiceControllerProvider.overrideWith(
            (ref) => VoiceController(ref, session: FakeSession()),
          ),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(apiProvider)
          .link
          .uploadLedger
          .opened('01a29cb2-1d51-7e39-a4c8-9c4084af3a6d');
      container
          .read(sessionProvider)
          .set(
            mode == WebSessionMode.native
                ? _tokens
                : const api.TokenPair(
                    userId: 'user-1',
                    accessToken: 'access',
                    refreshToken: '',
                    accessExpiresAt: 0,
                  ),
          );
      return container;
    }

    /// Signs out and lets the deadline pass, with a little to spare.
    Future<void> signOutAndWait(
      WidgetTester tester,
      ProviderContainer container,
    ) async {
      var done = false;
      unawaited(signOutVia(container.read).then((_) => done = true));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(done, isTrue, reason: 'signed out within twelve seconds');
    }

    testWidgets('signs the person out here, the logout already sent', (
      tester,
    ) async {
      final container = silent();

      await signOutAndWait(tester, container);

      expect(container.read(sessionProvider).isSignedIn, isFalse);
      expect(calls, contains('POST /auth/logout'));
      await tester.pump(const Duration(minutes: 2));
    });

    testWidgets('a late reply leaves whoever signed in since alone', (
      tester,
    ) async {
      final container = silent();
      await signOutAndWait(tester, container);
      container.read(sessionProvider).set(_tokens);

      logout.complete(http.Response('', 204));
      await tester.pump(const Duration(minutes: 2));

      expect(container.read(sessionProvider).isSignedIn, isTrue);
    });

    testWidgets('a late failure does too', (tester) async {
      final container = silent();
      await signOutAndWait(tester, container);
      container.read(sessionProvider).set(_tokens);

      logout.complete(http.Response('{}', 500));
      await tester.pump(const Duration(minutes: 2));

      expect(container.read(sessionProvider).isSignedIn, isTrue);
    });

    testWidgets('a browser keeps the sign-out to finish later', (tester) async {
      final container = silent(mode: WebSessionMode.cookie);

      await signOutAndWait(tester, container);

      expect(
        container.read(pendingSignOutsProvider).waitsFor(fakeBaseUrl),
        isTrue,
      );
      await tester.pump(const Duration(minutes: 2));
      container.dispose();
    });
  });

  group('a browser sign-out the server never heard of', () {
    ProviderContainer browser(http.Response Function() logout) {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          webSessionModeProvider.overrideWithValue(WebSessionMode.cookie),
          serverUrlProvider.overrideWithValue(fakeBaseUrl),
          syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
          pushControllerProvider.overrideWith((ref) => _NoopPush(ref)),
          storeProvider.overrideWith((ref) async => throw StateError('n/a')),
          mockApiOverride(
            (request) async =>
                const {
                  '/auth/logout',
                  '/auth/refresh',
                }.contains(request.url.path)
                ? logout()
                : http.Response('', 204),
          ),
          channelJoinMutedProvider.overrideWithValue((_) async => false),
          voiceControllerProvider.overrideWith(
            (ref) => VoiceController(ref, session: FakeSession()),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    void signIn(ProviderContainer container) => container
        .read(sessionProvider)
        .set(
          const api.TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: '',
            accessExpiresAt: 0,
          ),
        );

    test('is remembered until the same person signs in again', () async {
      final container = browser(() => throw http.ClientException('offline'));
      signIn(container);
      await signOutVia(container.read);

      final pending = container.read(pendingSignOutsProvider);
      expect(container.read(sessionProvider).isSignedIn, isFalse);
      expect(pending.waitsFor(fakeBaseUrl), isTrue);

      signIn(container);
      await pumpEventQueue();
      expect(pending.waitsFor(fakeBaseUrl), isFalse);
    });

    test('is remembered when something in front refused it', () async {
      final container = browser(() => http.Response('<html>', 401));
      signIn(container);
      await signOutVia(container.read);
      expect(container.read(sessionProvider).isSignedIn, isFalse);
      expect(
        container.read(pendingSignOutsProvider).waitsFor(fakeBaseUrl),
        isTrue,
      );
    });

    test('is not remembered when the server took it', () async {
      final container = browser(() => http.Response('', 204));
      signIn(container);
      await signOutVia(container.read);
      await pumpEventQueue();
      expect(
        container.read(pendingSignOutsProvider).waitsFor(fakeBaseUrl),
        isFalse,
      );
    });
  });

  ProviderContainer signedIn(List<Override> overrides) {
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        pushControllerProvider.overrideWith((ref) => _NoopPush(ref)),
        storeProvider.overrideWith((ref) async => throw StateError('n/a')),
        channelJoinMutedProvider.overrideWithValue((_) async => false),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: FakeSession()),
        ),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  testWidgets('a connection that never closes does not hold the sign-out', (
    tester,
  ) async {
    final container = signedIn([
      syncControllerProvider.overrideWith((ref) => _NeverStops(ref)),
      mockApiOverride((_) async => http.Response('', 204)),
    ]);
    var done = false;
    unawaited(signOutVia(container.read).then((_) => done = true));

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(done, isTrue);
    expect(container.read(sessionProvider).isSignedIn, isFalse);
  });

  for (final browser in [true, false]) {
    final fate = browser ? 'cancelled in a browser' : 'left to arrive natively';
    testWidgets('a logout unanswered at the deadline is $fate', (tester) async {
      final wire = _Unanswering();
      final container = signedIn([
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
        apiProvider.overrideWith(
          (ref) => api.SlimmApi(
            baseUrl: fakeBaseUrl,
            session: ref.watch(sessionProvider),
            httpClient: wire,
            webSession: browser,
          ),
        ),
      ]);
      var cancelled = false;
      unawaited(signOutVia(container.read));
      await tester.pump(const Duration(seconds: 5));
      final logout = wire.sent.singleWhere((r) => r.url.path == '/auth/logout');
      if (logout case http.Abortable(:final abortTrigger?)) {
        unawaited(abortTrigger.then((_) => cancelled = true));
      }
      expect(cancelled, isFalse);

      await tester.pump(signOutDeadline);

      expect(cancelled, browser);
      await tester.pump(const Duration(minutes: 2));
    });
  }
}
