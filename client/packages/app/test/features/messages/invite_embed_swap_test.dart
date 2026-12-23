// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What happens as the held card becomes the loaded one: a second press,
/// keyboard focus and what a screen reader is told.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/invite_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/invite_embed.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

/// Pumps one foreign invite; [status] is what its server answers with.
Future<List<String>> _pump(
  WidgetTester tester, {
  required List<String> joins,
  int Function()? status,
  bool usable = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  final client = MockClient(
    (request) async => http.Response(
      jsonEncode({
        'usable': usable,
        'community': {'name': 'Ridgeline', 'member_count': 12},
      }),
      status?.call() ?? 200,
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        serverUrlProvider.overrideWithValue(Uri.parse('https://home.example')),
        probeApiProvider.overrideWithValue(
          (baseUrl) => api.SlimmApi(
            baseUrl: baseUrl,
            httpClient: client,
            unvouched: true,
          ),
        ),
        inviteEmbedActionProvider.overrideWithValue((server, code) async {
          joins.add(code);
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: InviteEmbedList(urls: ['https://other.example/invite/abc123']),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
  return joins;
}

void main() {
  testWidgets('a second click where Show invite was does not join', (
    tester,
  ) async {
    final joins = <String>[];
    await _pump(tester, joins: joins);
    await tester.tap(find.text('Show invite'));
    await pumpFrames(tester);
    await tester.tap(find.text('Join'));
    expect(joins, isEmpty);

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Join'));
    expect(joins, ['abc123']);
  });

  testWidgets('keyboard focus stays on the button as the card loads', (
    tester,
  ) async {
    final joins = <String>[];
    await _pump(tester, joins: joins);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(joins, ['abc123']);
  });

  for (final (name, usable, status, said) in [
    ('the Space', true, 200, 'Invite to Ridgeline loaded'),
    ('an unusable invite', false, 200, 'Invite expired or invalid'),
    ('a failure', true, 500, 'Could not load this invite'),
  ]) {
    testWidgets('a screen reader is told about $name', (tester) async {
      await _pump(tester, joins: [], usable: usable, status: () => status);
      expect(tester.takeAnnouncements(), isEmpty);
      await tester.tap(find.text('Show invite'));
      await pumpFrames(tester);
      expect(tester.takeAnnouncements().map((a) => a.message), [said]);
    });
  }
}
