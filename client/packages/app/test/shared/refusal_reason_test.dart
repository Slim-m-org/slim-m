// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A refusal that carries the server's reason shows it (decisions 0100 and
/// 0048), while a bare refusal and one no server of ours wrote stay general.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/link_previews_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../channel_history_harness.dart';
import '../features/composer/composer_harness.dart' show sendButton;
import '../support/fake_api.dart';

const _json = {'content-type': 'application/json'};
const _general = 'you are not allowed to do that.';
const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

http.Response _refusal(String error) =>
    http.Response(jsonEncode({'error': error}), 403, headers: _json);

void main() {
  /// Sends a line the server answers with [refusal], and hands back every text on screen.
  Future<String> sendRefusedWith(
    WidgetTester tester,
    http.Response refusal,
  ) async {
    await mountChannel(
      tester,
      serverSeqs: const [1],
      seededSeqs: const [1],
      answerFirst: (request) async => switch (request.url.path) {
        '/channels/c1/permissions' => http.Response(
          jsonEncode({
            'permissions':
                Perm.viewChannel | Perm.sendMessages | Perm.attachFiles,
          }),
          200,
          headers: _json,
        ),
        '/channels/c1/messages' when request.method == 'POST' => refusal,
        _ => null,
      },
    );
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText && !w.readOnly),
      'see https://example.org',
    );
    await tester.pump();
    await tester.tap(sendButton);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final texts = [
      for (final e
          in find
              .textContaining('Could not send', findRichText: true)
              .evaluate())
        switch (e.widget) {
          final Text t => t.data ?? t.textSpan?.toPlainText() ?? '',
          final RichText t => t.text.toPlainText(),
          _ => '',
        },
    ].join('\n');
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
    return texts;
  }

  testWidgets('control: a bare refusal stays general', (tester) async {
    final shown = await sendRefusedWith(
      tester,
      _refusal('insufficient permissions'),
    );
    expect(shown, contains(_general));
  });

  testWidgets('control: a refusal from a proxy stays general', (tester) async {
    final shown = await sendRefusedWith(
      tester,
      http.Response('<html>403 Forbidden</html>', 403),
    );
    expect(shown, contains(_general));
  });

  // The wording of `rejection` in http/module_hooks/chain.rs.
  testWidgets("a module's reason reaches the sender", (tester) async {
    final shown = await sendRefusedWith(
      tester,
      _refusal('Word filter blocked this message: no links in this channel'),
    );
    expect(shown, contains('no links in this channel'));
  });

  // SECOND_FACTOR_REQUIRED in http/extract.rs.
  testWidgets('an administrator is told to turn on two-factor sign-in', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride(
          (request) async => request.method == 'PATCH'
              ? _refusal(
                  'turn on two-factor sign-in in your account settings '
                  'before using administrator powers',
                )
              : http.Response('{"enabled":false}', 200, headers: _json),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(
            body: SingleChildScrollView(child: LinkPreviewsSection()),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(
      find.bySemanticsLabel('Preview links for the whole Space'),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.textContaining('Could not change link previews'),
      findsOneWidget,
    );
    expect(find.textContaining('two-factor sign-in'), findsOneWidget);
  });
}
