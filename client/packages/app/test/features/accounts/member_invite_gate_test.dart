// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member who opens an invite to their own Space is asked about its role,
/// and told when it gives nothing.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/features/accounts/widgets/member_invite_gate.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'ann',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

void main() {
  /// Opens code `TEAM42`; [role] is what the check tells a member.
  Future<({List<String> asked, ProviderContainer container})> open(
    WidgetTester tester, {
    String? role,
  }) async {
    final asked = <String>[];
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride((request) async {
          asked.add('${request.method} ${request.url.path}');
          if (request.method == 'POST') return http.Response('', 204);
          final member = request.headers['authorization'] == 'Bearer access';
          return http.Response(
            jsonEncode({
              'usable': true,
              'community': {
                'name': 'Home',
                'member_count': 3,
                'invited_by': null,
                'uses_remaining': null,
                'expires_at': null,
                'role_name': ?(member ? role : null),
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    container.read(memberInviteProvider.notifier).state = 'TEAM42';
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(body: MemberInviteGate(child: SizedBox())),
        ),
      ),
    );
    await _frames(tester);
    return (asked: asked, container: container);
  }

  testWidgets('an invite with a role asks, then takes it', (tester) async {
    final (:asked, :container) = await open(tester, role: 'Team');
    expect(find.text('Do you want the role Team?'), findsOneWidget);
    expect(asked, ['GET /me', 'GET /invites/TEAM42/check']);

    await tester.tap(find.text('Get the role'));
    await _frames(tester);

    expect(asked, contains('POST /invites/TEAM42/role'));
    expect(asked, isNot(contains('POST /invites/TEAM42/redeem')));
    expect(
      container.read(toastsProvider).single.message,
      'You now have the role Team.',
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('saying no takes nothing', (tester) async {
    final (:asked, container: _) = await open(tester, role: 'Team');
    await tester.tap(find.text('No'));
    await _frames(tester);
    expect(asked, ['GET /me', 'GET /invites/TEAM42/check']);
  });

  testWidgets('an invite that names no role says it changed nothing', (
    tester,
  ) async {
    final (:asked, :container) = await open(tester);
    expect(asked, ['GET /me', 'GET /invites/TEAM42/check']);
    expect(
      container.read(toastsProvider).single.message,
      'You are already in this Space. The invite changed nothing.',
    );
    await tester.pump(const Duration(seconds: 5));
  });
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
