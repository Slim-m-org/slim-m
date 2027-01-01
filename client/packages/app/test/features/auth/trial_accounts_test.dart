// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Trial accounts from the client's side: the join choice, the shell banner
/// and its keep flow, the sign-out choice, the tag and the two switches.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/widgets/sign_out_confirm.dart';
import 'package:slimm_app/src/features/auth/providers/sign_in_identity.dart';
import 'package:slimm_app/src/features/auth/providers/signup_keys.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_join_steps.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_register.dart';
import 'package:slimm_app/src/features/auth/widgets/trial_banner_host.dart';
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/features/members/widgets/invite_landing_card.dart';
import 'package:slimm_app/src/features/members/widgets/invite_landing_view.dart';
import 'package:slimm_app/src/features/messages/widgets/author_label.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';
import 'package:slimm_app/src/features/settings/widgets/trial_accounts_row.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/invite_sheet.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

api.Me _me({required bool trial}) => api.Me(
  id: 'self',
  username: 'self',
  displayName: 'Self',
  createdAt: 0,
  permissions: 0,
  trial: trial,
);

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: const {'content-type': 'application/json'},
);

const _version = api.Version(name: 's', version: '1', protocol: 1);

void main() {
  group('the join choice', () {
    final server = Uri.parse('https://chat.example');
    HeldInvite checked({required bool allowsTrial}) =>
        HeldInvite(pending: 'CODE', server: server, allowsTrial: allowsTrial);

    test(
      'trial is offered only when the invite and the Space both allow it',
      () {
        final on = api.Version.fromJson({
          'name': 's',
          'version': '1',
          'protocol': 1,
          'trial_accounts': true,
        });
        expect(checked(allowsTrial: true).trialOfferedOn(server, on), isTrue);
        expect(checked(allowsTrial: false).trialOfferedOn(server, on), isFalse);
        expect(
          checked(allowsTrial: true).trialOfferedOn(server, _version),
          isFalse,
        );
        expect(
          checked(allowsTrial: true).trialOfferedOn(server, null),
          isFalse,
        );
      },
    );

    testWidgets('the landing leads with Try it now when a trial is offered', (
      tester,
    ) async {
      var tried = 0;
      var joined = 0;
      Widget view({VoidCallback? onTry}) => MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: InviteLandingView(
            card: const InviteLandingCard(
              name: 'Home',
              memberCount: 3,
              description: '',
              invitedBy: 'Nia',
            ),
            onBack: () {},
            onJoin: () => joined++,
            onTry: onTry,
          ),
        ),
      );
      await tester.pumpWidget(view());
      expect(find.text('Try it now'), findsNothing);
      expect(find.text('Join'), findsOneWidget);

      await tester.pumpWidget(view(onTry: () => tried++));
      await tester.tap(find.text('Try it now'));
      await tester.tap(find.text('Create a full account'));
      expect((tried, joined), (1, 1));
      expect(find.text('Join'), findsNothing);
    });
  });

  group('the banner', () {
    Future<(ProviderContainer, List<String>)> pump(
      WidgetTester tester, {
      required bool trial,
    }) async {
      var kept = !trial;
      final calls = <String>[];
      final container = await pumpInApp(
        tester,
        const TrialBannerHost(child: Text('shell')),
        settle: false,
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          meProvider.overrideWith((ref) async => _me(trial: !kept)),
          mockApiOverride((request) async {
            calls.add('${request.method} ${request.url.path} ${request.body}');
            if (request.url.path == '/account/keep') {
              kept = true;
              return http.Response('', 204);
            }
            return http.Response('{}', 404);
          }),
        ],
      );
      await pumpFrames(tester);
      return (container, calls);
    }

    testWidgets('on a wide window the message lines up with Keep it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, trial: true);
      final text = tester.getCenter(find.textContaining('Trial account.'));
      final button = tester.getCenter(find.text('Keep it'));
      expect((text.dy - button.dy).abs(), lessThanOrEqualTo(1));
    });

    testWidgets('a normal account has none', (tester) async {
      await pump(tester, trial: false);
      expect(find.textContaining('Trial account'), findsNothing);
      expect(find.text('shell'), findsOneWidget);
    });

    testWidgets('Keep it sets a password and the banner goes away', (
      tester,
    ) async {
      final (container, calls) = await pump(tester, trial: true);
      expect(find.textContaining('Trial account.'), findsOneWidget);
      expect(find.textContaining('7 days without a visit'), findsOneWidget);

      await tester.tap(find.text('Keep it'));
      await pumpFrames(tester);
      await tester.enterText(
        find.bySubtype<EditableText>().at(0),
        'correct horse battery',
      );
      await tester.enterText(
        find.bySubtype<EditableText>().at(1),
        'correct horse battery',
      );
      await pumpFrames(tester);
      await tester.tap(find.text('Keep account'));
      await waitUntil(tester, () => calls.isNotEmpty);
      await pumpFrames(tester);

      expect(calls.single, contains('POST /account/keep'));
      expect(calls.single, contains('correct horse battery'));
      expect(find.textContaining('Trial account.'), findsNothing);
      expect(container.read(firstRunControllerProvider).active, isTrue);
    });

    testWidgets('it is one thin line above the Space', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, trial: true);
      expect(tester.getTopLeft(find.text('shell')).dy, lessThanOrEqualTo(36));
    });

    testWidgets('a phone keeps it to one line by dropping the 7 days', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, trial: true);
      expect(find.textContaining('7 days'), findsNothing);
      final text = tester.getCenter(find.textContaining('Trial account.'));
      final button = tester.getCenter(find.text('Keep it'));
      expect((text.dy - button.dy).abs(), lessThanOrEqualTo(1));
    });
  });

  group('signing out of a trial account', () {
    Future<List<String>> pump(
      WidgetTester tester, {
      required bool trial,
    }) async {
      final calls = <String>[];
      late BuildContext captured;
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          meProvider.overrideWith((ref) async => _me(trial: trial)),
          mockApiOverride((request) async {
            calls.add('${request.method} ${request.url.path}');
            return http.Response('', 204);
          }),
        ],
      );
      addTearDown(container.dispose);
      container.read(effectiveMeProvider);
      await container.read(meProvider.future);
      container.invalidate(effectiveMeProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Builder(
              builder: (context) {
                captured = context;
                return const Scaffold();
              },
            ),
          ),
        ),
      );
      SignOutChoice? picked;
      final asked = askSignOut(
        captured,
        container.read,
      ).then((c) => picked = c);
      await pumpFrames(tester);
      if (trial) {
        expect(find.text('Keep it for now'), findsOneWidget);
        expect(find.text('Delete it now'), findsOneWidget);
        await tester.tap(find.text('Delete it now'));
        await pumpFrames(tester);
      }
      await asked;
      calls.add('choice ${picked?.name}');
      return calls;
    }

    testWidgets('a trial account is asked, and can delete itself', (
      tester,
    ) async {
      expect(await pump(tester, trial: true), ['choice deleteTrial']);
    });
  });

  group('the Trial tag', () {
    testWidgets('sits after a trial author name and not after another', (
      tester,
    ) async {
      Widget row(bool trial) => MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Row(
            children: [
              const Text('Ada'),
              ...authorBadges(
                api.UserProfile(
                  id: 'u',
                  username: 'ada',
                  displayName: 'Ada',
                  createdAt: 0,
                  trial: trial,
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(row(true));
      expect(find.text('TRIAL'), findsOneWidget);
      await tester.pumpWidget(row(false));
      expect(find.text('TRIAL'), findsNothing);
    });
  });

  group('the switches', () {
    testWidgets('the Space setting sends trial_accounts', (tester) async {
      final patched = <Map<String, dynamic>>[];
      var stored = false;
      await pumpInApp(
        tester,
        const TrialAccountsRow(),
        settle: false,
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          mockApiOverride((request) async {
            if (request.method == 'PATCH') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              patched.add(body);
              stored = body['trial_accounts'] as bool;
            }
            return _json({'join_policy': 'invite', 'trial_accounts': stored});
          }),
        ],
      );
      await pumpFrames(tester);
      expect(find.text(trialAccountsLabel), findsOneWidget);
      await tester.tap(find.bySubtype<AppToggle>());
      await pumpFrames(tester);
      expect(patched, [
        {'trial_accounts': true},
      ]);
    });

    Future<List<Map<String, dynamic>>> pumpInvites(
      WidgetTester tester, {
      required bool spaceOn,
    }) async {
      final created = <Map<String, dynamic>>[];
      await pumpInApp(
        tester,
        const InvitesTabScreen(),
        settle: false,
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          myPermissionsProvider.overrideWithValue(
            Perm.createInvite | Perm.manageServer,
          ),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          mockApiOverride((request) async {
            if (request.url.path == '/space/settings') {
              return _json({
                'join_policy': 'invite',
                'trial_accounts': spaceOn,
              });
            }
            if (request.method == 'POST' && request.url.path == '/invites') {
              created.add(jsonDecode(request.body) as Map<String, dynamic>);
              return _json({
                'code': 'abc',
                'uses': 0,
                'created_at': 0,
                'revoked': false,
                'usable': true,
              });
            }
            return _json(request.url.path == '/invites' ? [] : {});
          }),
        ],
      );
      await pumpFrames(tester);
      return created;
    }

    testWidgets('the invite switch is hidden while the Space setting is off', (
      tester,
    ) async {
      await pumpInvites(tester, spaceOn: false);
      await openInviteSheet(tester);
      expect(find.text('Allow trial accounts'), findsNothing);
    });

    testWidgets('the invite switch is sent with the new invite', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final created = await pumpInvites(tester, spaceOn: true);
      await openInviteSheet(tester);
      expect(find.text('Allow trial accounts'), findsOneWidget);
      await tester.ensureVisible(find.text('Allow trial accounts'));
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('Allow trial accounts'),
            matching: find.bySubtype<SettingsToggleRow>(),
          ),
          matching: find.bySubtype<AppToggle>(),
        ),
      );
      await pumpFrames(tester);
      await submitInvite(tester);
      expect(created.single['allow_trial'], isTrue);
    });
  });

  test(
    'pressing again sends the same sign-up key, another name a new one',
    () async {
      final sent = <String>[];
      final client = api.SlimmApi(
        baseUrl: Uri.parse('https://chat.example'),
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          sent.add(body['signup_key'] as String);
          throw http.ClientException('connection closed');
        }),
      );
      addTearDown(client.close);
      final keys = SignupKeys();
      for (final name in ['visitor', 'visitor', 'other']) {
        await expectLater(
          registerTrialAccount(
            client,
            const SignInIdentity(
              deviceName: 'phone',
              clientKind: 'android',
              clientVersion: null,
              installId: null,
            ),
            justRegistered: StateController(false),
            username: name,
            invite: 'CODE',
            signupKeys: keys,
          ),
          throwsA(isA<api.TransportException>()),
        );
      }
      expect(sent[0], sent[1]);
      expect(sent[2], isNot(sent[0]));
      expect(sent[0].length, greaterThanOrEqualTo(32));
    },
  );
}
