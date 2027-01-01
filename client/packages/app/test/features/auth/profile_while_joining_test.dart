// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joining with a profile from another Space, or as somebody new (decisions 0174 and 0175).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/async_wait.dart';
import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import '../../support/start_from_steps.dart';
import '../../support/way_in_space.dart' show tapButton;
import '../members/profile_copy_rig.dart';

final _address = Uri.parse('https://chat.example');

class _Joined {
  final here = ProfileServer('new');
  final old = ProfileServer.full();
  final second = ProfileServer('bea', {'display_name': 'Bea'});
  final registered = <Map<String, dynamic>>[];

  Future<http.Response> answer(http.Request request) async {
    switch (request.url.path) {
      case '/version':
        return jsonHttpResponse({
          'name': 'slim-m',
          'space_name': 'Hearth',
          'version': '0.177.0',
          'protocol': 1,
          'capabilities': ['report', 'block', usernameCheckCapability],
        });
      case '/auth/username/check':
        return jsonHttpResponse({'exists': false});
      case '/auth/register':
        registered.add(jsonDecode(request.body) as Map<String, dynamic>);
        return jsonHttpResponse(
          const TokenPair(
            userId: 'new',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 1 << 50,
          ).toJson(),
        );
    }
    return here.answer(request);
  }
}

/// Another Space whose app has not been told who is signed in there, so nothing is picked unasked.
class _Unknown extends EffectiveMe {
  @override
  Me? build() => null;
}

Override _named(String name) => serverInfoProvider.overrideWith(
  (ref) async =>
      Version(name: 'slim-m', version: '1', protocol: 1, spaceName: name),
);

Future<_Joined> _open(
  WidgetTester tester, {
  int others = 1,
  Size size = const Size(390, 1800),
}) async {
  SharedPreferences.setMockInitialValues({});
  final joined = _Joined();
  final client = MockClient(joined.answer);
  final sources = [
    joined.old.source('https://old.example', [
      _named('Old maps'),
      effectiveMeProvider.overrideWith(_Unknown.new),
    ]),
    joined.second.source('https://second.example', [
      _named('Second'),
      effectiveMeProvider.overrideWith(_Unknown.new),
    ]),
  ].take(others).toList();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWith((ref) => _address),
      firstContactServersProvider.overrideWith(
        (ref) => {identityHandleFor(_address)},
      ),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
      profileSourcesProvider.overrideWith((ref) => sources),
      apiProvider.overrideWith((ref) {
        final api = SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: client,
        );
        ref.onDispose(api.close);
        return api;
      }),
    ],
  );
  addTearDown(container.dispose);
  tester.view.physicalSize = size;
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
  return joined;
}

Future<void> _toCreateStep(WidgetTester tester) async {
  await submitUntilCreateStep(
    tester,
    username: 'newcomer',
    password: 'the old one',
    button: 'Continue',
  );
  await tester.enterText(signInField('Password'), 'a long password');
}

Future<void> _create(WidgetTester tester) async {
  await tester.ensureVisible(signInButton('Create account'));
  await submitCreate(tester);
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await pumpFrames(tester, frames: 10);
}

const _useOld = 'Your profile from Old maps';

void main() {
  setUpAll(mockAppVersion);

  testWidgets('a name not known yet picks nobody, and then nothing is copied', (
    tester,
  ) async {
    final joined = await _open(tester);
    await _toCreateStep(tester);
    expect(startingFrom(tester), 'New profile');
    await openStartFrom(tester);
    expect(find.text(_useOld), findsOneWidget);
    await tester.tap(find.text('New profile').last);
    await pumpFrames(tester, frames: 20);
    await _create(tester);
    expect(joined.registered, hasLength(1));
    expect(joined.here.writes, isEmpty);
    expect(joined.old.asked, isEmpty, reason: 'the other Space is not asked');
  });

  testWidgets('one tap brings the whole profile along', (tester) async {
    final joined = await _open(tester);
    await _toCreateStep(tester);
    await startFrom(tester, _useOld);
    await _tap(tester, 'See what is copied');
    expect(find.text('Ann of Maps'), findsOneWidget);
    await _create(tester);
    expect(joined.here.me['display_name'], 'Ann of Maps');
    expect(joined.here.me['about'], longAbout);
    expect(joined.here.pictures['banner'], animatedBanner);
    expect(joined.registered.single.keys, isNot(contains('display_name')));
    expect(joined.registered.single['username'], 'newcomer');
    expect(
      jsonEncode(joined.registered.single),
      isNot(contains('old.example')),
    );
  });

  testWidgets('the username comes along as a start, never over a typed one', (
    tester,
  ) async {
    await _open(tester);
    String typed() =>
        tester.widget<AppInput>(signInField('Username')).controller!.text;
    await tapButton(tester, 'Create an account');
    await startFrom(tester, _useOld);
    await _settleCopy(tester);
    expect(typed(), 'ann');
    await startFrom(tester, 'New profile');
    await tester.enterText(signInField('Username'), 'newcomer');
    await startFrom(tester, _useOld);
    expect(typed(), 'newcomer');
  });

  testWidgets('back to fresh after a look copies nothing', (tester) async {
    final joined = await _open(tester);
    await _toCreateStep(tester);
    await startFrom(tester, _useOld);
    await startFrom(tester, 'New profile');
    await _create(tester);
    expect(joined.registered, hasLength(1));
    expect(joined.here.writes, isEmpty);
  });

  testWidgets('with several Spaces another one can be picked', (tester) async {
    final joined = await _open(tester, others: 2);
    await _toCreateStep(tester);
    await startFrom(tester, 'Your profile from Second');
    await _tap(tester, 'See what is copied');
    expect(find.text('Bea'), findsOneWidget);
    await _create(tester);
    expect(joined.here.me['display_name'], 'Bea');
  });

  testWidgets('signed in nowhere else, nothing is asked', (tester) async {
    await _open(tester, others: 0);
    await _toCreateStep(tester);
    expect(signInButton('Create account'), findsOneWidget);
    expect(startFromField, findsNothing);
  });

  testWidgets('somebody signing in is not asked', (tester) async {
    await _open(tester);
    expect(startFromField, findsNothing);
  });
}

Future<void> _settleCopy(WidgetTester tester) async {
  await tester.runAsync(() => pumpEventQueue(times: 50));
  await pumpFrames(tester);
}
