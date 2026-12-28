// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Your own card offers "Change nickname" only while you hold CHANGE_NICKNAME,
/// and saving it calls `PUT /me/nickname` (decision 0144).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/call_header_fixture.dart' show FakePresence;
import '../../support/fake_api.dart';
import '../../support/member_card_menu.dart';

const _tokens = api.TokenPair(
  userId: 'user-self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _self = api.UserProfile(
  id: 'user-self',
  username: 'self',
  displayName: 'self',
  createdAt: 0,
);

Future<List<String>> _open(WidgetTester tester, {required int bits}) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final seen = <String>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        presenceControllerProvider.overrideWith((ref) => FakePresence(ref, {})),
        myPermissionsProvider.overrideWithValue(bits),
        membersProvider.overrideWith((ref) async => [_self]),
        meProvider.overrideWith(
          (ref) async => api.Me(
            id: 'user-self',
            username: 'self',
            displayName: 'self',
            createdAt: 0,
            permissions: bits,
          ),
        ),
        mockApiOverride((request) async {
          if (request.url.path.endsWith('/nickname')) {
            seen.add('${request.method} ${request.url.path} ${request.body}');
          }
          return http.Response('', 204);
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MemberProfileBody(
              profile: _self,
              compact: false,
              onDone: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return seen;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('without CHANGE_NICKNAME the own card has no such row', (
    tester,
  ) async {
    await _open(tester, bits: Perm.viewChannel);

    await openEditProfile(tester);
    expect(find.text('Profile settings'), findsOneWidget);
    expect(find.text('Change nickname'), findsNothing);
  });

  testWidgets('with it, saving puts the trimmed name on /me/nickname', (
    tester,
  ) async {
    final seen = await _open(tester, bits: Perm.changeNickname);

    await openEditProfile(tester);
    await tester.tap(find.text('Change nickname'));
    await _settle(tester);
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText),
      '  House DJ ',
    );
    await tester.pump();
    await tester.tap(find.text('Save name'));
    await _settle(tester);

    expect(seen, [
      'PUT /me/nickname ${jsonEncode({'nickname': 'House DJ'})}',
    ]);
  });
}
