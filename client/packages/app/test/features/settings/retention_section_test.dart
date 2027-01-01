// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The retention control shows the window the server holds, including one set
/// outside the four presets.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/keep_messages_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/settings_select.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _label = 'Keep messages';

Future<void> _pump(WidgetTester tester, int days, {int status = 200}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        apiProvider.overrideWith((ref) {
          final built = api.SlimmApi(
            baseUrl: Uri.parse('http://localhost:8080'),
            session: ref.watch(sessionProvider),
            httpClient: MockClient(
              (_) async => http.Response(
                jsonEncode({'retention_days': days}),
                status,
                headers: {'content-type': 'application/json'},
              ),
            ),
          );
          ref.onDispose(built.close);
          return built;
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: const Scaffold(
          body: SingleChildScrollView(child: KeepMessagesRow()),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('a failed load shows an error with a retry, not Forever', (
    tester,
  ) async {
    await _pump(tester, 30, status: 500);

    expect(find.text('Forever'), findsNothing);
    expect(find.byWidgetPredicate((w) => w is AppErrorState), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('a window outside the presets is a choice of its own', (
    tester,
  ) async {
    await _pump(tester, 45);

    expect(shownChoice(tester, _label), '45 days');
    expect(
      [for (final c in selectRow(tester, _label).choices) c.label],
      ['Forever', '1 year', '90 days', '45 days', '30 days'],
    );
  });

  testWidgets('a preset window is shown as itself', (tester) async {
    await _pump(tester, 90);

    expect(shownChoice(tester, _label), '90 days');
    expect(selectRow(tester, _label).choices, hasLength(4));
    expect(
      find.text('Deletes messages from before ${retentionCutoff(90)}.'),
      findsOneWidget,
    );
  });

  testWidgets('Forever deletes nothing and says no date', (tester) async {
    await _pump(tester, 0);

    expect(shownChoice(tester, _label), 'Forever');
    expect(find.textContaining('Deletes messages'), findsNothing);
  });
}
