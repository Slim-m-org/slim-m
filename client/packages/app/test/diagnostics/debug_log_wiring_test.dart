// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real router, API provider and failing features, read back from the
/// report: screens and requests are named, and nothing typed comes with them.
library;

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/diagnostics/debug_log.dart';
import 'package:slimm_app/src/diagnostics/debug_log_submission.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_hold.dart';
import 'package:slimm_app/src/features/auth/screens/invite_code_check.dart';
import 'package:slimm_app/src/features/messages/providers/message_actions.dart';
import 'package:slimm_app/src/features/messages/providers/message_search.dart';
import 'package:slimm_app/src/features/messages/providers/message_search_query.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../support/fake_sync.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  accessExpiresAt: 0,
);

ProviderContainer _container(SlimmDatabase db, MockClient client) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      databaseProvider.overrideWith((ref) => db),
      serverIdentityGateProvider.overrideWith(_OpenGate.new),
      apiHttpClientProvider.overrideWithValue(() => client),
    ],
  );
  container
      .read(chosenServerProvider.notifier)
      .restore(Uri.parse('http://localhost:8080'));
  container.read(sessionProvider).set(_tokens);
  AppLog.install(container.read(debugLogProvider.notifier));
  return container;
}

String _report(ProviderContainer container) =>
    debugLogSubmission(container.read(debugLogProvider.notifier).asReport());

void main() {
  tearDown(() => AppLog.install(null));

  testWidgets('screens are named by their route, never by what is in it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = SlimmDatabase(NativeDatabase.memory());
    final container = _container(
      db,
      MockClient((_) async => http.Response('{}', 404)),
    );
    final router = container.read(routerProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
        ),
      ),
    );
    Future<void> visit(void Function(GoRouter) move) async {
      move(router);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await visit((r) => r.go('/channels/zzchannel'));
    await visit((r) => r.push('${Routes.adminRoles}/zzrole'));
    await visit(
      (r) => r.go('${Routes.personalSettings}?pane=troubleshooting&x=zzq'),
    );
    await visit((r) => r.go('/zznowhere/zzsecret'));

    final report = _report(container);
    expect(report, contains('screen /channels/:channelId'));
    expect(report, contains('${Routes.adminRoles}/:roleId'));
    expect(
      report,
      contains('screen ${Routes.personalSettings} troubleshooting'),
    );
    expect(report, isNot(contains('zz')));
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 30));
    await db.close();
  });

  test('a request is stepped with its ids replaced', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final db = SlimmDatabase(NativeDatabase.memory());
    final container = _container(
      db,
      MockClient((_) async => http.Response('', 204)),
    );
    final client = container.read(apiProvider);
    // The report scrubs addresses again, so what the client hands over is read too.
    final handed = <String>[];
    final wired = client.onAction!;
    client.onAction = (action, status) {
      handed.add(action);
      wired(action, status);
    };
    await client.deleteMessage(
      channelId: 'zzchannel-id',
      messageId: 'zzmessage-id',
    );
    expect(
      _report(container),
      matches(r'\[step\]  DELETE [a-z/{}-]*messages/\{\} 204'),
    );
    expect(_report(container), isNot(contains('zz')));
    expect(handed, ['DELETE /channels/{}/messages/{}']);
    container.dispose();
    await db.close();
  });

  test('what was typed stays out when every request fails offline', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final db = SlimmDatabase(NativeDatabase.memory());
    final offline = MockClient(
      (request) async =>
          throw http.ClientException('Connection failed', request.url),
    );
    final container = _container(db, offline);
    final api = container.read(apiProvider);
    await searchMessages(container.read, parseSearchQuery('zzquery'));
    await api
        .fetchLinkPreview('https://zzhost.example/zzpage?q=zzparam')
        .then<void>(
          (_) {},
          onError: ignoreError(LogTag.net, 'Could not fetch a link preview'),
        );
    await inviteCodeProblem(
      SlimmApi(
        baseUrl: Uri.parse('http://zzserver.example'),
        httpClient: offline,
      ),
      'zzcode',
    );
    // The composer retries an upload for ten minutes, so the one request is asked for.
    await api
        .uploadAttachment(Uint8List(8), filename: 'zzfile.png')
        .then<void>(
          (_) {},
          onError: ignoreError(LogTag.media, 'Could not upload a file'),
        );
    await sendOptimistically(
      container.read,
      id: 'message-1',
      channelId: 'channel-1',
      authorId: 'user-1',
      content: 'zzwords',
    ).catchError((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final report = _report(container);
    for (final asked in [
      'GET /search/messages failed',
      'GET /link-preview failed',
      '/invites/{}',
      'POST /attachments failed',
      'send the message',
    ]) {
      expect(report, contains(asked));
    }
    expect(report, isNot(contains('zz')));
    container.dispose();
    await db.close();
  });
}

class _OpenGate extends ServerIdentityGate {
  _OpenGate(super.ref);

  @override
  TrustGate forClient() =>
      () => null;
}
