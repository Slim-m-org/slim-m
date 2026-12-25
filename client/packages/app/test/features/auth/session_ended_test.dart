// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in screen says why it is there and fills in who was signed in, also after a restart (decision 0162).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/session_ended.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_session_ended_notice.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';

final _server = Uri.parse('https://space.example');

const _tokens = TokenPair(
  userId: 'u1',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

ProviderContainer _launch({bool signedIn = false}) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWithValue(_server),
      meProvider.overrideWith(
        (ref) async => const Me(
          id: 'u1',
          username: 'bea',
          displayName: 'Bea',
          createdAt: 0,
          permissions: 0,
        ),
      ),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(
          baseUrl: baseUrl,
          httpClient: MockClient((_) async => http.Response('', 503)),
        ),
      ),
    ],
  );
  if (signedIn) container.read(sessionProvider).set(_tokens);
  container.listen(sessionEndedProvider, (_, _) {});
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(
    () =>
        SharedPreferences.setMockInitialValues({signedInAsKey(_server): 'ann'}),
  );

  Future<EndedSession?> ended(ProviderContainer container) async {
    await container.read(preferencesProvider.future);
    await pumpEventQueue();
    return container.read(sessionEndedProvider);
  }

  test('an end on the server is still explained after a restart, until a '
      'sign-in', () async {
    final first = _launch(signedIn: true);
    expect(await ended(first), isNull);
    first.read(sessionProvider).clear(end: SessionEnd.expired);
    expect((await ended(first))?.end, SessionEnd.expired);
    first.dispose();

    final second = _launch();
    final kept = await ended(second);
    expect(kept?.end, SessionEnd.expired);
    expect(kept?.username, 'ann');
    second.read(sessionProvider).set(_tokens);
    expect(await ended(second), isNull);
    second.dispose();

    final third = _launch();
    addTearDown(third.dispose);
    expect(await ended(third), isNull);
  });

  test('the username is learned while signed in', () async {
    SharedPreferences.setMockInitialValues({});
    final container = _launch(signedIn: true);
    addTearDown(container.dispose);
    container.listen(rememberUsernameProvider, (_, _) {});
    await ended(container);
    container.read(sessionProvider).clear(end: SessionEnd.reused);
    expect((await ended(container))?.username, 'bea');
  });

  test('Sign Out and a deleted account forget the name', () async {
    for (final end in [SessionEnd.byUser, SessionEnd.accountDeleted]) {
      final container = _launch(signedIn: true);
      await ended(container);
      container.read(sessionProvider).clear(end: end);
      expect((await ended(container))?.username, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(signedInAsKey(_server)), isNull, reason: end.name);
      container.dispose();
    }
  });

  test(
    'a sign-out in another tab does not leave the name in this one',
    () async {
      final container = _launch(signedIn: true);
      addTearDown(container.dispose);
      await ended(container);
      container.read(sessionProvider).adopt(null);
      final here = await ended(container);
      expect(here?.end, SessionEnd.otherTab);
      expect(here?.username, isNull);
    },
  );

  test('every end is one sentence, and the person\'s own is none', () {
    for (final end in SessionEnd.values) {
      final sentence = sessionEndSentence(end);
      if (end == SessionEnd.byUser || end == SessionEnd.signInAgain) {
        expect(sentence, isNull);
      } else {
        expect(sentence, matches(r'^You were signed out[^.]*\.$'));
      }
    }
  });

  testWidgets('the form opens with the reason and the username', (
    tester,
  ) async {
    final container = _launch(signedIn: true);
    addTearDown(container.dispose);
    await tester.runAsync(() => ended(container));
    container.read(sessionProvider).clear(end: SessionEnd.signedOut);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const SignInScreen(),
        ),
      ),
    );
    await pumpFrames(tester, frames: 30);

    expect(
      find.text(sessionEndSentence(SessionEnd.signedOut)!),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextField, 'ann'), findsOneWidget);
  });
}
