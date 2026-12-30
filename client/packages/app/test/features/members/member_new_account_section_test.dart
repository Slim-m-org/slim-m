// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Lifting the new account limits from one member, inside Moderate.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/member_new_account_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

Future<List<String>> _pump(
  WidgetTester tester, {
  int? secondsLeft = 7200,
  int permissions = Perm.kickMembers,
}) async {
  final calls = <String>[];
  var left = secondsLeft;
  final container = ProviderContainer(
    overrides: [
      myPermissionsProvider.overrideWithValue(permissions),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'mod',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'DELETE') {
          left = null;
          return http.Response('', 204);
        }
        return http.Response(
          jsonEncode({'seconds_left': left}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: MemberNewAccountSection(userId: 'new')),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return calls;
}

void main() {
  testWidgets('shows the time left and lifts it', (tester) async {
    final calls = await _pump(tester);
    expect(
      find.textContaining(RegExp('limited for 2h more', caseSensitive: false)),
      findsOneWidget,
    );

    await tester.tap(find.text('Lift limits'));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }

    expect(calls, contains('DELETE /members/new/new-account'));
    expect(find.text('Lift limits'), findsNothing);
  });

  testWidgets('nothing for a member who is not limited', (tester) async {
    await _pump(tester, secondsLeft: null);
    expect(find.text('Lift limits'), findsNothing);
  });

  testWidgets('nothing is asked without the right to remove members', (
    tester,
  ) async {
    final calls = await _pump(tester, permissions: 0);
    expect(calls, isEmpty);
    expect(find.text('Lift limits'), findsNothing);
  });
}
