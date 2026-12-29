// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Delete it now" on a trial account, when the server does not delete it:
/// the person is told and still signed in, since nobody can sign back in to it.
library;

import 'dart:io' show SocketException;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/widgets/personal_account_sections.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../voice/voice_controller_harness.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _NoopPush extends PushController {
  _NoopPush(super.ref);

  @override
  Future<void> register() async {}
}

Future<ProviderContainer> _deleteIt(
  WidgetTester tester,
  http.Response Function() onDelete,
) async {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      pushControllerProvider.overrideWith(_NoopPush.new),
      storeProvider.overrideWith((ref) async => throw StateError('n/a')),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
      meProvider.overrideWith(
        (ref) async => const api.Me(
          id: 'self',
          username: 'self',
          displayName: 'Self',
          createdAt: 0,
          permissions: 0,
          trial: true,
        ),
      ),
      mockApiOverride((request) async {
        if (request.method == 'DELETE' && request.url.path == '/account') {
          return onDelete();
        }
        return http.Response('', 204);
      }),
    ],
  );
  addTearDown(container.dispose);
  container.listen(effectiveMeProvider, (_, _) {});
  await container.read(meProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: SignOutRow()),
      ),
    ),
  );
  await tester.tap(find.text('Sign out'));
  await pumpFrames(tester);
  await tester.tap(find.text('Delete it now'));
  await pumpFrames(tester);
  await tester.pump(const Duration(seconds: 11));
  await pumpFrames(tester);
  return container;
}

void main() {
  testWidgets('control: a deletion that went through signs the person out', (
    tester,
  ) async {
    final container = await _deleteIt(tester, () => http.Response('', 204));
    expect(container.read(sessionProvider).isSignedIn, isFalse);
  });

  for (final (name, answer) in [
    ('the server cannot be reached', () => throw const SocketException('no')),
    // Deleting is in the password class of requests, which is limited.
    (
      'the server asks to wait',
      () => http.Response('{"error":"rate limited"}', 429),
    ),
    ('the server fails', () => http.Response('{"error":"internal"}', 500)),
  ]) {
    testWidgets('$name: still signed in, and told', (tester) async {
      final container = await _deleteIt(tester, answer);
      expect(container.read(sessionProvider).isSignedIn, isTrue);
      expect(find.textContaining('delete'), findsWidgets);
    });
  }
}
