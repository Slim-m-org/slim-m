// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deleting an account takes the same traces off the device as signing out
/// does: the saved Jellyfin login and the debug log.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/diagnostics/debug_log.dart';
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/settings/widgets/personal_account_sections.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_credential_store.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_direct_client.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);
const _media = 'https://media.example';
const _line = 'Joined the call in #budget';

void main() {
  late InMemoryKeyStore keys;
  late ProviderContainer container;

  Future<void> signedInWithTraces() async {
    keys = InMemoryKeyStore();
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(keys),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        syncControllerProvider.overrideWith(NoopSyncController.new),
        // DELETE /account, the logout and the push token all answer 204.
        mockApiOverride(
          (request) async => request.url.path == '/auth/totp'
              ? http.Response(
                  '{"enabled":false,"pending":false,'
                  '"recovery_codes_remaining":0,"policy":"optional",'
                  '"confirmed_at":null}',
                  200,
                )
              : http.Response('', 204),
        ),
      ],
    );
    addTearDown(container.dispose);
    await JellyfinCredentialStore(keys).save(
      'user-1',
      _media,
      const JellyfinSession(token: 'secret', userId: 'jf'),
    );
    container
        .read(debugLogProvider.notifier)
        .record(LogTag.ui, _line, level: LogLevel.info);
  }

  Future<void> deleteAccount(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: AccountSection()),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await settle();
    await tester.tap(find.text('Delete account...'));
    await settle();
    await tester.tap(find.text('Delete permanently'));
    await settle();
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText && w.obscureText),
      'correct horse',
    );
    await settle();
    await tester.tap(find.widgetWithText(AppButton, 'Delete permanently'));
    await settle();
    expect(container.read(sessionProvider).tokens, isNull);
  }

  Future<JellyfinSession?> login() =>
      JellyfinCredentialStore(keys).load('user-1', _media);
  bool logged() =>
      container.read(debugLogProvider).any((e) => e.message.contains(_line));

  test('control: signing out removes both', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await signedInWithTraces();
    expect(await login(), isNotNull);
    expect(container.read(debugLogProvider), isNotEmpty);
    await signOutVia(container.read);
    expect(await login(), isNull);
    expect(container.read(debugLogProvider), isEmpty);
  });

  testWidgets('deleting the account removes the Jellyfin login', (
    tester,
  ) async {
    await signedInWithTraces();
    await deleteAccount(tester);
    expect(await login(), isNull);
  });

  testWidgets('deleting the account empties the debug log', (tester) async {
    await signedInWithTraces();
    expect(logged(), isTrue);
    await deleteAccount(tester);
    expect(logged(), isFalse);
  });
}
