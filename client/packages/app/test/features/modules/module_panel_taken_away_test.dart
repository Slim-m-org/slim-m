// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A docked panel closes, or says it is gone, once the server no longer lists
/// it: the full-screen page of the same panel says "not available".
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/providers/module_panels.dart';
import 'package:slimm_data/data.dart';

import '../settings/home_shell_harness.dart';
import 'module_panel_fixture.dart';

/// The board's server until [gone]; then the list is empty and a run is
/// refused as `http/module_commands.rs` refuses a module that is switched off.
class _Server {
  final _board = BoardServer();
  bool gone = false;

  MockClient client() {
    final board = _board.client();
    return MockClient((request) async {
      final path = request.url.path;
      if (gone && path == '/modules/panels') {
        return http.Response(jsonEncode(const <Object>[]), 200);
      }
      if (gone && path == '/modules/board/commands/board') {
        return http.Response('{"error":"module is not enabled"}', 409);
      }
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..body = request.body;
      return http.Response.fromStream(await board.send(copy));
    });
  }
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

void main() {
  Future<bool> stepShown(
    WidgetTester tester, {
    required String at,
    required bool docked,
    required bool gone,
  }) async {
    final server = _Server();
    final s = setup(httpClient: server.client(), signedIn: true);
    await MessageStore(s.db).upsertChannels([
      const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ]);
    await pumpAtWidth(tester, s.container, 1280, location: at);
    if (docked) {
      s.container.read(openModulePanelProvider.notifier).state = boardPanel;
    }
    await _settle(tester);
    expect(find.text('Count 0'), findsOneWidget);
    if (gone) {
      server.gone = true;
      s.container.invalidate(modulePanelsProvider);
      await _settle(tester);
      await s.container.read(modulePanelsProvider.future);
      await _settle(tester);
    }
    final shown = find.bySemanticsLabel('Step forward').evaluate().isNotEmpty;
    await teardown(tester, s.container, s.db);
    return shown;
  }

  testWidgets('control: a listed panel stays docked', (tester) async {
    expect(
      await stepShown(tester, at: '/channels/c1', docked: true, gone: false),
      isTrue,
    );
  });

  testWidgets('a docked panel no longer listed goes away', (tester) async {
    expect(
      await stepShown(tester, at: '/channels/c1', docked: true, gone: true),
      isFalse,
    );
  });
}
