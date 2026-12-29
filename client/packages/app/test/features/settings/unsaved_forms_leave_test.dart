// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Leaving a settings form with typed or switched but unsaved edits asks first,
/// whichever form it is: Space profile, welcome message, rules, a module's
/// access, a channel's general settings, the wake phrase, photo file types and
/// the emoji limit.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_setup/screens/admin_setup_steps.dart';
import 'package:slimm_app/src/features/channels/screens/channel_settings_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_module_screen.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../dock_manifest_fixture.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../channels/channel_management_harness.dart' show channel, tokens;

const _question = 'Discard your changes?';
const _setupStep = '/setup-step';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _reply(http.Request request) => switch (request.url.path) {
  '/space/settings' => _json({
    'name': 'Hearth',
    'join_policy': 'invite',
    'totp_policy': 'optional',
    'description': '',
    'banner_updated_at': null,
    'icon_updated_at': null,
    'welcome_enabled': false,
    'welcome_channel_id': null,
    'welcome_message': '',
    'call_transcription': 'always',
    'voice_commands': true,
  }),
  '/space/join-gate' => _json({
    'enabled': false,
    'rules': '',
    'rules_channel_id': null,
    'joins_paused': false,
  }),
  '/version' => _json({'name': 'slim-m', 'version': '1', 'protocol': 1}),
  '/space/dock/modules' => _json([
    {'id': 'ladder', 'name': 'ladder', 'version': '1.0.0', 'summary': 's'},
  ]),
  '/space/dock/installed' => _json([
    {
      'id': 'ladder',
      'name': 'ladder',
      'version': '1.0.0',
      'artifact_sha256': dockManifestJson('l', '1')['artifact']['sha256'],
      'approved_capabilities': ['kv.store'],
      'approved_host_capabilities': ['kv.store'],
      'extension_points': <Object>[],
      'enabled': true,
      'installed_at': 1,
    },
  ]),
  '/space/dock/modules/ladder' => _json(
    dockManifestJson('ladder', '1.0.0', capabilities: ['kv.store']),
  ),
  '/space/emoji-limit' => _json({'limit': 100}),
  '/space/media-compression' => _json({
    'enabled': true,
    'extensions': ['jpg'],
    'default_extensions': ['jpg'],
    'supported_extensions': ['jpg', 'tiff'],
    'metadata': 'keep',
    'keep_original': false,
  }),
  _ => _json(<Object>[]),
};

const _permissions = Perm.manageServer | Perm.manageChannels | Perm.viewChannel;

Future<GoRouter> _open(
  WidgetTester tester,
  String location, {
  Object? extra,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(_permissions),
      storeProvider.overrideWith((ref) async {
        final db = data.SlimmDatabase(NativeDatabase.memory());
        ref.onDispose(db.close);
        return data.MessageStore(db);
      }),
      mockApiOverride((request) async => _reply(request)),
    ],
  );
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('app below')),
      GoRoute(
        path: Routes.spaceSettings,
        pageBuilder: (context, state) => modalPage(
          context,
          SpaceSettingsScreen(initialPaneId: state.uri.queryParameters['pane']),
        ),
      ),
      GoRoute(
        path: _setupStep,
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(
            child: AdminSetupStepBody(step: AdminSetupStep.joining),
          ),
        ),
      ),
      GoRoute(
        path: '${Routes.adminDock}/:moduleId',
        pageBuilder: (context, state) => modalPage(
          context,
          DockModuleScreen(moduleId: state.pathParameters['moduleId']!),
        ),
      ),
      GoRoute(
        path: Routes.channelSettings,
        pageBuilder: (context, state) => modalPage(
          context,
          ChannelSettingsScreen(args: state.extra as ChannelSettingsRouteArgs?),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
  unawaited(router.push(location, extra: extra));
  await pumpFrames(tester, frames: 30);
  return router;
}

Future<void> _type(WidgetTester tester, String field, String text) async {
  final input = find.byWidgetPredicate(
    (w) => w is AppInput && w.semanticLabel == field,
  );
  await tester.ensureVisible(input);
  await tester.enterText(input, text);
  await pumpFrames(tester);
  expect(find.text(text), findsWidgets);
}

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await pumpFrames(tester, frames: 30);
}

void main() {
  final close = find.byTooltip('Close settings');
  final otherPane = find.text('Last online');

  for (final (way, leave) in [
    ('closing settings', close),
    ('opening another pane', otherPane),
  ]) {
    testWidgets('Space profile: $way asks about a typed name', (tester) async {
      await _open(tester, '${Routes.spaceSettings}?pane=customize');
      await _type(tester, 'Space name', 'Hearth Home');
      expect(find.text('Save changes'), findsOneWidget);

      await _press(tester, leave.first);
      expect(find.text(_question), findsOneWidget);
    });

    testWidgets('Welcome message: $way asks about a typed message', (
      tester,
    ) async {
      await _open(tester, '${Routes.spaceSettings}?pane=customize');
      await _type(tester, 'Welcome message', 'Hello there');

      await _press(tester, leave.first);
      expect(find.text(_question), findsOneWidget);
    });

    testWidgets('Rules: $way asks about typed rules', (tester) async {
      await _open(tester, '${Routes.spaceSettings}?pane=joining');
      await _type(tester, 'Rules', 'No shouting.');

      await _press(tester, leave.first);
      expect(find.text(_question), findsOneWidget);
    });
  }

  testWidgets('Two drafts on one pane ask once, and either alone still asks', (
    tester,
  ) async {
    await _open(tester, '${Routes.spaceSettings}?pane=customize');
    await _type(tester, 'Space name', 'Hearth Home');
    await _type(tester, 'Welcome message', 'Hello there');

    await _press(tester, close);
    expect(find.text(_question), findsOneWidget);
    await _press(tester, find.text('Keep editing'));
    expect(find.text(_question), findsNothing);

    await _type(tester, 'Welcome message', '');
    await _press(tester, close);
    expect(find.text(_question), findsOneWidget);
    await _press(tester, find.text('Discard').last);
    expect(find.text('app below'), findsOneWidget);
  });

  testWidgets('A system back with two drafts on a route asks once', (
    tester,
  ) async {
    await _open(
      tester,
      Routes.channelSettings,
      extra: ChannelSettingsRouteArgs(
        channel: channel('c1', 'general'),
        wasOpen: false,
      ),
    );
    await _type(tester, 'Channel description', 'All the news');
    await _type(tester, 'Channel name', 'news');

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text(_question), findsOneWidget);
    await _press(tester, find.text('Discard').last);
    expect(find.text(_question), findsNothing);
    expect(find.text('Channel description'), findsNothing);
  });

  testWidgets('Voice commands: closing asks about a typed wake phrase', (
    tester,
  ) async {
    await _open(tester, '${Routes.spaceSettings}?pane=space-voice');
    await _type(tester, 'Wake phrase', 'hey there hearth');

    await _press(tester, close);
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('Photo file types: closing asks about typed types', (
    tester,
  ) async {
    await _open(tester, '${Routes.spaceSettings}?pane=retention');
    await _type(tester, 'File types to compress', 'jpg, tiff');

    await _press(tester, close);
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('Emoji limit: closing asks about a typed limit', (tester) async {
    await _open(tester, '${Routes.spaceSettings}?pane=emoji');
    await _type(tester, 'Custom emoji limit', '40');

    await _press(tester, close);
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('First-run setup: its sections never ask', (tester) async {
    await _open(tester, _setupStep);
    await _type(tester, 'Rules', 'No shouting.');

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text(_question), findsNothing);
    expect(find.text('app below'), findsOneWidget);
  });

  testWidgets('Module access: going back asks about a flipped switch', (
    tester,
  ) async {
    await _open(tester, '${Routes.adminDock}/ladder');
    final access = find.bySemanticsLabel('Remember data for ladder');
    await tester.ensureVisible(access);
    await _press(tester, access);
    expect(find.text('Save changes'), findsOneWidget);

    await _press(tester, find.byTooltip('Back to Modules'));
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('Channel settings: going back asks about a typed description', (
    tester,
  ) async {
    await _open(
      tester,
      Routes.channelSettings,
      extra: ChannelSettingsRouteArgs(
        channel: channel('c1', 'general'),
        wasOpen: false,
      ),
    );
    await _type(tester, 'Channel description', 'All the news');

    await _press(tester, find.byTooltip('Back to general'));
    expect(find.text(_question), findsOneWidget);
  });
}
