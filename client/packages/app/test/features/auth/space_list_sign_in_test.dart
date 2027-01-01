// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in screen and the list of Spaces: the official one is looked at
/// for a list, any other one never is (decision 0174).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_state.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/async_wait.dart';
import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import '../space_list/space_list_rig.dart';

/// Signs in at [address] while [officialAddress] is the official one; the server there has a list.
Future<(ListServer, SpaceListKeeper)> _signIn(
  WidgetTester tester, {
  required Uri address,
  required Uri officialAddress,
}) async {
  SharedPreferences.setMockInitialValues({});
  final server = ListServer();
  await server.plant(listOf([games]));
  final client = MockClient(
    (request) async => switch (request.url.path) {
      '/version' => jsonHttpResponse({
        'name': 'slim-m',
        // A server can call itself anything.
        'space_name': officialAddress.host,
        'version': '0.177.0',
        'protocol': 1,
        'capabilities': ['report', 'block', usernameCheckCapability],
      }),
      '/auth/username/check' => jsonHttpResponse({'exists': true}),
      '/auth/login' => jsonHttpResponse(
        const TokenPair(
          userId: me,
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 1 << 50,
        ).toJson(),
      ),
      '/me/space-list' || '/me/space-list/open' => server.answer(request),
      _ => http.Response('', 404),
    },
  );
  final keys = InMemoryKeyStore();
  late final ProviderContainer container;
  final keeper = SpaceListKeeper(
    store: SpaceListStore(keys),
    makeKey: quickKey,
    host: SpaceListHost(
      official: officialAddress,
      account: () =>
          OfficialAccount(userId: me, api: container.read(apiProvider)),
      spaces: () => const [],
      leave: (_) async => true,
    ),
  );
  addTearDown(keeper.dispose);
  container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(keys),
      serverUrlProvider.overrideWith((ref) => address),
      accountSlotProvider.overrideWithValue(
        AccountSlot(
          account: Account.forServer(address),
          chooseServer: (_, _) => throw UnimplementedError(),
        ),
      ),
      spaceListKeeperProvider.overrideWith((ref) => keeper),
      firstContactServersProvider.overrideWith(
        (ref) => {identityHandleFor(address)},
      ),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
      apiProvider.overrideWith((ref) {
        final api = SlimmApi(
          baseUrl: address,
          session: ref.watch(sessionProvider),
          httpClient: client,
        );
        ref.onDispose(api.close);
        return api;
      }),
    ],
  );
  addTearDown(container.dispose);
  tester.view.physicalSize = const Size(390, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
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
  await submitUntilCreateStep(
    tester,
    username: 'ann',
    password: password,
    button: 'Continue',
  );
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(container.read(sessionProvider).isSignedIn, isTrue);
  return (server, keeper);
}

void main() {
  setUpAll(mockAppVersion);

  testWidgets('signing in to the official Space looks for a list', (
    tester,
  ) async {
    final address = Uri.parse('https://chat.example');
    final (server, keeper) = await _signIn(
      tester,
      address: address,
      officialAddress: address,
    );
    expect(server.asked, ['GET /me/space-list', 'POST /me/space-list/open']);
    expect(keeper.asks, isTrue);
  });

  testWidgets('one that only bears its name is not asked', (tester) async {
    final (server, keeper) = await _signIn(
      tester,
      address: Uri.parse('https://chat.example'),
      officialAddress: Uri.parse('https://slim-m.space'),
    );
    expect(server.asked, isEmpty);
    expect(keeper.asks, isFalse);
    expect(keeper.saved.userId, isNull);
  });
}
