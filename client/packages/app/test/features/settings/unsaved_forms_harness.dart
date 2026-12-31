// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fake server and the routes the unsaved-form tests open their forms on.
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
import 'package:slimm_app/src/features/settings/screens/admin/photo_rows.dart';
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
import '../channels/channel_management_harness.dart' show tokens;

const discardQuestion = 'Discard your changes?';
const setupStep = '/setup-step';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

/// Holds every write until completed, to leave a form while its save runs.
Completer<void>? holdWrites;
bool refuseWrites = false;
final storedWrites = <String, Map<String, Object?>>{};

Future<http.Response> _serve(http.Request request) async {
  final path = request.url.path;
  if (request.method == 'POST' && path == '/invites') {
    return _json({
      'code': 'FRESH',
      'uses': 0,
      'created_at': 0,
      'revoked': false,
      'usable': true,
    });
  }
  if (request.method != 'GET') {
    await holdWrites?.future;
    if (refuseWrites) return http.Response('{"error":"boom"}', 500);
    final before = jsonDecode(_reply(request).body);
    storedWrites[path] = {
      if (before is Map<String, dynamic>) ...before,
      ...?storedWrites[path],
      ...jsonDecode(request.body) as Map<String, dynamic>,
    };
  }
  final stored = storedWrites[path];
  return stored == null ? _reply(request) : _json(stored);
}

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

Future<GoRouter> openForm(
  WidgetTester tester,
  String location, {
  Object? extra,
  int permissions = _permissions,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(permissions),
      storeProvider.overrideWith((ref) async {
        final db = data.SlimmDatabase(NativeDatabase.memory());
        ref.onDispose(db.close);
        return data.MessageStore(db);
      }),
      mockApiOverride(_serve),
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
        path: setupStep,
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(
            child: AdminSetupStepBody(step: AdminSetupStep.joining),
          ),
        ),
      ),
      GoRoute(
        path: Routes.adminDockModulePattern,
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
  final formats = find.byKey(photoFormatsFoldKey);
  if (formats.evaluate().isNotEmpty) await press(tester, formats);
  return router;
}

Finder _input(String field) =>
    find.byWidgetPredicate((w) => w is AppInput && w.semanticLabel == field);

Future<void> typeInto(WidgetTester tester, String field, String text) async {
  final input = _input(field);
  await tester.ensureVisible(input);
  await tester.enterText(input, text);
  await pumpFrames(tester);
  expect(find.text(text), findsWidgets);
}

Future<void> press(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await pumpFrames(tester, frames: 30);
}

/// Presses the first [label] button that can be, below the field [under] if it is named.
Future<void> pressSave(
  WidgetTester tester,
  String label, {
  String? under,
}) async {
  final top = under == null ? null : tester.getTopLeft(_input(under)).dy;
  final buttons = find.byWidgetPredicate(
    (w) => w is AppButton && !w.disabled && w.label == label,
  );
  for (final (i, _) in buttons.evaluate().indexed) {
    final button = buttons.at(i);
    if (top != null && tester.getTopLeft(button).dy < top) continue;
    await tester.ensureVisible(button);
    return press(tester, button);
  }
  fail('no $label to press');
}
