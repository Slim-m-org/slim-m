// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A waiting account gets the waiting screen, not a broken connection: the
/// sync stands still and the router leads nowhere else until it is let in.
library;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/join_wait/providers/join_wait_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_app/src/routing/redirects.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';
import 'package:slimm_data/data.dart' show MessageStore, SlimmDatabase;
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/join_server.dart';
import '../first_run/first_run_harness.dart' show FakePush;

const _ticket = 'POST /auth/ws-ticket';

ProviderContainer _container(JoinServer server, {bool isSignedIn = true}) {
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(tokens: isSignedIn ? joinTokens : null),
      ),
      databaseProvider.overrideWith((ref) => db),
      storeProvider.overrideWith((ref) => MessageStore(db)),
      pushControllerProvider.overrideWith(
        (ref) => FakePush(PushStatus.unsupportedPlatform),
      ),
      mockApiOverride((request) async {
        if (request.url.path == '/auth/ws-ticket' && server.steps.isNotEmpty) {
          server.asked.add(_ticket);
          return joinJson({
            'error': 'you are waiting to be let in',
            'code': api.joinPendingCode,
          }, 403);
        }
        if (request.url.path == '/sync') {
          return http.Response('{"messages":[],"has_more":false}', 200);
        }
        if (const {'/categories', '/dms'}.contains(request.url.path)) {
          return joinJson(const <Object>[]);
        }
        return server.answer(request);
      }),
    ],
  );
  addTearDown(db.close);
  addTearDown(container.dispose);
  return container;
}

Future<void> _until(bool Function() isSo) async {
  for (var i = 0; i < 400 && !isSo(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(isSo(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  test('a refused socket becomes the wait, and no retry follows', () async {
    final server = JoinServer(steps: ['approval']);
    final container = _container(server);
    container.read(syncControllerProvider);
    await _until(() => container.read(joinWaitProvider).status != null);
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    expect(server.count(_ticket), 1);
    expect(container.read(syncFailureProvider), isNull);

    server.steps = [];
    await container.read(joinWaitProvider.notifier).refresh();
    expect(container.read(joinWaitProvider).holds, isFalse);
    await _until(() => server.count(_ticket) == 2);
  });

  test('a fresh sign-in is asked about before the sync starts', () async {
    final server = JoinServer(steps: ['approval']);
    final container = _container(server, isSignedIn: false);
    container.read(syncControllerProvider);
    container.read(joinWaitProvider.notifier).signingIn();
    container.read(sessionProvider).set(joinTokens);
    await _until(() => container.read(joinWaitProvider).status != null);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(server.count('GET /channels'), 0);
    expect(server.count(_ticket), 0);
  });

  test('a server without the checks opens at once', () async {
    final server = JoinServer()..hasChecks = false;
    final container = _container(server, isSignedIn: false);
    container.read(syncControllerProvider);
    container.read(joinWaitProvider.notifier).signingIn();
    container.read(sessionProvider).set(joinTokens);
    await _until(() => server.count(_ticket) > 0);
    expect(container.read(joinWaitProvider).holds, isFalse);
  });

  test('the next start remembers that the account waits', () async {
    final server = JoinServer(steps: ['approval']);
    final container = _container(server);
    final prefs = await container.read(preferencesProvider.future);
    await prefs.setBool(
      joinWaitingKey(container.read(serverUrlProvider)),
      true,
    );
    expect(container.read(joinWaitProvider).phase, JoinWaitPhase.waiting);
    container.read(syncControllerProvider);
    await _until(() => container.read(joinWaitProvider).status != null);
    expect(server.count('GET /channels'), 0);
  });

  test('only the rules left open the app, as they always did', () async {
    final server = JoinServer(steps: ['rules']);
    final container = _container(server, isSignedIn: false);
    container.read(joinWaitProvider.notifier).signingIn();
    container.read(sessionProvider).set(joinTokens);
    await _until(() => server.count('GET /join/status') > 0);
    await _until(() => !container.read(joinWaitProvider).holds);
  });

  test('the router keeps a waiting account on its page, and only there', () {
    String? to(String location, {bool waits = true, bool signedIn = true}) =>
        sessionRedirect(
          signedIn: signedIn,
          location: location,
          signedOutHome: Routes.signIn,
          sharePending: false,
          waitsToJoin: waits,
        );
    expect(to(Routes.channels), Routes.joinWait);
    expect(to(Routes.spaceSettings), Routes.joinWait);
    expect(to(Routes.signIn), Routes.joinWait);
    expect(to(Routes.joinWait), isNull);
    expect(to(Routes.joinWait, waits: false), Routes.channels);
    expect(to(Routes.joinWait, signedIn: false), Routes.signIn);
  });
}
