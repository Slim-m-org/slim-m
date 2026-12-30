// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A docked module panel, its scene and a refused app launch belong to the
/// person who made them; the next one to sign in on the device starts without.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/modules/providers/app_launches.dart';
import 'package:slimm_app/src/features/modules/providers/module_panels.dart';
import 'package:slimm_app/src/features/modules/widgets/module_panel_slot.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_session_end.dart';
import 'package:slimm_data/data.dart';

import '../settings/home_shell_harness.dart';
import 'module_panel_fixture.dart';

const _next = api.TokenPair(
  userId: 'cleo',
  accessToken: 'c',
  refreshToken: 'c',
  accessExpiresAt: 0,
);

final _refProvider = Provider<Ref>((ref) => ref);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

/// What the sync controller does when a session ends, then a sign-in.
Future<void> _handOver(ProviderContainer container) async {
  container.read(sessionProvider).clear();
  await clearSessionState(container.read(_refProvider), leaver: 'bob');
  container.read(sessionProvider).set(_next);
}

void main() {
  Future<({ProviderContainer container, SlimmDatabase db, BoardServer server})>
  pressedOnce(WidgetTester tester) async {
    final server = BoardServer();
    final s = setup(httpClient: server.client(), signedIn: true);
    const channels = [
      api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ];
    await MessageStore(s.db).upsertChannels(channels);
    await pumpAtWidth(tester, s.container, 1280, location: '/channels/c1');
    s.container.read(openModulePanelProvider.notifier).state = boardPanel;
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Step forward'));
    await _settle(tester);
    expect(find.text('Count 1'), findsOneWidget);
    s.container.read(dockedThreadsProvider.notifier).state = {'c9': 't9'};
    final handedOver = _handOver(s.container);
    await _settle(tester);
    await handedOver;
    await MessageStore(s.db).upsertChannels(channels);
    await _settle(tester);
    return (container: s.container, db: s.db, server: server);
  }

  testWidgets('control: a docked thread is gone for the next person', (
    tester,
  ) async {
    final s = await pressedOnce(tester);
    expect(s.container.read(dockedThreadsProvider), isEmpty);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('the panel is not still docked for the next person', (
    tester,
  ) async {
    final s = await pressedOnce(tester);
    final docked = find.byKey(ModulePanelSlot.paneKey).evaluate().length;
    await teardown(tester, s.container, s.db);
    expect(docked, 0);
  });

  testWidgets('the panel opened by the next person asks for its own scene', (
    tester,
  ) async {
    final s = await pressedOnce(tester);
    s.container.read(openModulePanelProvider.notifier).state = boardPanel;
    await _settle(tester);
    final carried = find.text('Count 1').evaluate().length;
    final firstRuns = s.server.firstRuns;
    await teardown(tester, s.container, s.db);
    expect(carried, 0, reason: "the last person's scene is on screen");
    expect(firstRuns, 2, reason: 'one first frame per person');
  });

  testWidgets('a press by the next person sends no held state of the last', (
    tester,
  ) async {
    final s = await pressedOnce(tester);
    s.container.read(openModulePanelProvider.notifier).state = boardPanel;
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Step forward'));
    await _settle(tester);
    final sent = jsonDecode(s.server.inputs.last) as Map<String, Object?>;
    await teardown(tester, s.container, s.db);
    expect(sent['state'], '0');
  });

  test('an app refused to the last person launches for the next', () async {
    var allowed = false;
    final s = setup(
      signedIn: true,
      httpClient: MockClient((request) async {
        // The server's own words for a member without the module's right.
        if (!allowed) {
          return http.Response('{"error":"insufficient permissions"}', 403);
        }
        return http.Response(
          '{"ok":true,"output":"hello"}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(() async {
      s.container.dispose();
      await s.db.close();
    });
    const surface = api.AppSurface(moduleId: 'board', command: 'board');
    final launches = s.container.read(appLaunchesProvider.notifier);
    await launches.launch('m1', surface);
    expect(s.container.read(appLaunchesProvider)['m1']?.error, isNotNull);

    await _handOver(s.container);
    allowed = true;
    await s.container.read(appLaunchesProvider.notifier).launch('m1', surface);

    expect(s.container.read(appLaunchesProvider)['m1']?.error, isNull);
  });
}
