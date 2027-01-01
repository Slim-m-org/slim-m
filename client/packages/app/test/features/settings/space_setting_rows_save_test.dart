// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every one-row Space setting saves the same way: it moves at once, says
/// "Saved", and goes back with the reason when the server refuses.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/widgets/join_check_rows.dart';
import 'package:slimm_app/src/features/settings/widgets/join_pause_row.dart';
import 'package:slimm_app/src/features/settings/widgets/join_policy_row.dart';
import 'package:slimm_app/src/features/settings/widgets/member_invites_row.dart';
import 'package:slimm_app/src/features/settings/widgets/new_account_limit_row.dart';
import 'package:slimm_app/src/features/settings/widgets/totp_policy_row.dart';
import 'package:slimm_app/src/features/settings/widgets/trial_accounts_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _settings = {
  'join_policy': 'invite',
  'totp_policy': 'optional',
  'trial_accounts': false,
  'new_account_limit_seconds': 3600,
  'new_account_limit_automatic': false,
};

const _checks = {
  'approval': false,
  'invite_counts': false,
  'returning': 'off',
  'returning_active': false,
  'known_account': false,
  'known_account_available': false,
  'email': false,
  'email_available': false,
};

const _gate = {'enabled': false, 'rules': '', 'joins_paused': false};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Reads answer from [served]; the one write waits on the returned completer.
Future<Completer<http.Response>> _pump(
  WidgetTester tester,
  Widget row,
  Map<String, Object> served,
) async {
  final write = Completer<http.Response>();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'admin',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(
        (request) async =>
            request.method == 'GET' ? _json(served) : write.future,
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: ListView(children: [row])),
      ),
    ),
  );
  await _frames(tester);
  return write;
}

Finder _toggle(String label, {required bool on}) => find.byWidgetPredicate(
  (w) => w is AppToggle && w.semanticLabel == label && w.value == on,
);

void main() {
  final selects =
      <(String, Widget, Map<String, Object>, String, String, String)>[
        (
          'who can join',
          const JoinPolicyRow(),
          _settings,
          'Who can join',
          'People with an invite',
          'Anyone with the address',
        ),
        (
          'two-factor',
          const TotpPolicyRow(),
          _settings,
          'Two-factor authentication',
          'Optional',
          'Required of admins',
        ),
        (
          'new account limits',
          const NewAccountLimitRow(),
          _settings,
          newAccountLimitsLabel,
          '1 hour',
          '7 days',
        ),
        (
          'returning check',
          const ReturningCheckRow(),
          _checks,
          'Check for banned people',
          'Never',
          'Always',
        ),
      ];

  for (final (name, row, served, label, before, after) in selects) {
    testWidgets('$name moves at once and says Saved', (tester) async {
      final write = await _pump(tester, row, served);
      await tester.tap(find.text(label));
      await _frames(tester);
      await tester.tap(find.text(after).last);
      await _frames(tester);
      expect(find.text(after), findsOneWidget);
      expect(find.text(before), findsNothing);

      write.complete(_json(served));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Saved'), findsOneWidget);
      await _frames(tester);
    });

    testWidgets('$name goes back with the reason', (tester) async {
      final write = await _pump(tester, row, served);
      await tester.tap(find.text(label));
      await _frames(tester);
      await tester.tap(find.text(after).last);
      await _frames(tester);

      write.complete(_json({'error': 'no', 'message': 'Not now.'}, 409));
      await _frames(tester);
      expect(find.text(before), findsOneWidget);
      expect(find.textContaining('Could not '), findsOneWidget);
    });
  }

  final toggles = <(String, Widget, Map<String, Object>)>[
    (trialAccountsLabel, const TrialAccountsRow(), _settings),
    ('Pause new members', const JoinPauseRow(), _gate),
    (
      'Approve new people',
      approvalRows(api.JoinChecks.fromJson(_checks)).single,
      _checks,
    ),
    ('Members can invite', const MemberInvitesRow(), _settings),
  ];

  for (final (label, row, served) in toggles) {
    testWidgets('$label moves at once and says Saved', (tester) async {
      final write = await _pump(tester, row, served);
      await tester.tap(_toggle(label, on: false));
      await _frames(tester);
      expect(_toggle(label, on: true), findsOneWidget);

      write.complete(_json(served));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Saved'), findsOneWidget);
      await _frames(tester);
    });

    testWidgets('$label goes back with the reason', (tester) async {
      final write = await _pump(tester, row, served);
      await tester.tap(_toggle(label, on: false));
      await _frames(tester);

      write.complete(_json({'error': 'no', 'message': 'Not now.'}, 409));
      await _frames(tester);
      expect(_toggle(label, on: false), findsOneWidget);
      expect(find.textContaining('Could not '), findsOneWidget);
    });
  }
}
