// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Dock: `GET /space/dock/modules`, `GET /space/dock/installed`, `GET
/// /space/dock/modules/{id}` and `POST .../install`. Exercises the real
/// client bindings through `SlimmApi` (a `MockClient` intercepts the HTTP
/// call itself), the same shape `storage_screen_test.dart` uses.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_module_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_screen.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import '../../support/dock_page_helpers.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/toast_host.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

final _fakeSha256 = List.filled(64, 'a').join();

const _indexEntry = {
  'id': 'code-exec',
  'name': 'Code Blocks',
  'version': '1.2.0',
  'summary': 'Run code snippets in a channel and post the output.',
};

Map<String, dynamic> _manifest() => {
  ..._indexEntry,
  'author': 'slim-m',
  'artifact': {
    'kind': 'wasm',
    'path': 'modules/code-exec/1.2.0/module.wasm',
    'sha256': _fakeSha256,
  },
  'runtime': {
    'backend': 'wasm',
    'limits': {'memory_mb': 64, 'wall_ms': 2000, 'fuel': 500000000},
  },
  'permissions': [
    {
      'key': 'run',
      'name': 'Execute code blocks',
      'description': 'Submit a snippet to run in this space.',
    },
  ],
  'capabilities': ['command.register', 'message.post'],
  'extension_points': [
    {'kind': 'command', 'name': 'run'},
  ],
};

Map<String, dynamic> _installedRow({
  required bool enabled,
  List<Map<String, dynamic>> extensionPoints = const [],
}) => {
  'id': 'code-exec',
  'name': 'Code Blocks',
  'version': '1.2.0',
  'artifact_sha256': _fakeSha256,
  'approved_capabilities': ['command.register', 'message.post'],
  'extension_points': extensionPoints,
  'enabled': enabled,
  'installed_at': 1000,
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

ProviderContainer _containerFor(MockClient client) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      apiProvider.overrideWith((ref) {
        final built = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: client,
        );
        ref.onDispose(built.close);
        return built;
      }),
    ],
  );
  return container;
}

/// The Dock and one module's screen on a real router, since opening a module
/// is a drill-down now rather than a sheet: the row navigates, and the way
/// back is the screen's own app bar.
Widget _app(ProviderContainer container) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp.router(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    routerConfig: GoRouter(
      initialLocation: Routes.adminDock,
      routes: [
        GoRoute(
          path: Routes.adminDock,
          builder: (context, state) => const DockScreen(),
        ),
        GoRoute(
          path: '${Routes.adminDock}/:moduleId',
          builder: (context, state) =>
              DockModuleScreen(moduleId: state.pathParameters['moduleId']!),
        ),
      ],
    ),
  ),
);

/// Opens the only module on screen the way a person does: anywhere on its row.
Future<void> _openModule(WidgetTester tester, String name) async {
  await tester.tap(find.text(name));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'browsing lists a module with its summary and state, not its version',
    (tester) async {
      final client = MockClient((request) async {
        if (request.url.path == '/space/dock/modules') {
          return _json([_indexEntry]);
        }
        if (request.url.path == '/space/dock/installed') {
          return _json(<Map<String, dynamic>>[]);
        }
        throw StateError(
          'unexpected request: ${request.method} ${request.url}',
        );
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      expect(find.text('Code Blocks'), findsOneWidget);
      expect(find.text('v1.2.0'), findsNothing);
      expect(
        find.text('Run code snippets in a channel and post the output.'),
        findsOneWidget,
      );
      // Not installed anywhere yet, so no state badge is drawn.
      expect(find.text('Enabled'), findsNothing);
      expect(find.text('Disabled'), findsNothing);
    },
  );

  for (final (label, size) in [
    ('phone', const Size(390, 800)),
    ('desktop', const Size(1100, 800)),
  ]) {
    testWidgets(
      'the Installed and Browse switch stays put while the list scrolls on a $label',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final many = [
          for (var i = 0; i < 40; i++)
            {
              'id': 'mod-$i',
              'name': 'Module $i',
              'version': '1.0.0',
              'summary': 'Does thing $i.',
            },
        ];
        final client = MockClient((request) async {
          if (request.url.path == '/space/dock/modules') return _json(many);
          if (request.url.path == '/space/dock/installed') {
            return _json(<Map<String, dynamic>>[]);
          }
          throw StateError(
            'unexpected request: ${request.method} ${request.url}',
          );
        });
        final container = _containerFor(client);
        addTearDown(container.dispose);
        await tester.pumpWidget(_app(container));
        await settleDock(tester);

        final before = tester.getTopLeft(find.text('Browse'));
        final row = tester.getTopLeft(find.text('Module 3')).dy;
        await tester.drag(find.text('Module 3'), const Offset(0, -600));
        await settleDock(tester);
        expect(
          tester.getTopLeft(find.text('Module 3')).dy,
          lessThan(row - 400),
          reason: 'the list scrolled',
        );

        expect(tester.getTopLeft(find.text('Browse')), before);
        await tester.tap(find.text('Installed'));
        await settleDock(tester);
        expect(find.text('No modules installed yet.'), findsOneWidget);
      },
    );
  }

  testWidgets('opening a module and installing it shows the install as done', (
    tester,
  ) async {
    // The host-access card sits above the button and needs the height.
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var installed = false;
    String? installedPath;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/space/dock/modules') {
        return _json([_indexEntry]);
      }
      if (path == '/space/dock/installed') {
        return _json(installed ? [_installedRow(enabled: false)] : <Object>[]);
      }
      if (path == '/space/dock/modules/code-exec') {
        return _json(_manifest());
      }
      if (path == '/space/dock/modules/code-exec/install' &&
          request.method == 'POST') {
        installedPath = path;
        installed = true;
        return _json(_installedRow(enabled: false));
      }
      if (path == '/roles') return _json(<Object>[]);
      throw StateError('unexpected request: ${request.method} ${request.url}');
    });
    final container = _containerFor(client);
    addTearDown(container.dispose);

    await tester.pumpWidget(_app(container));
    await tester.pumpAndSettle();

    await _openModule(tester, 'Code Blocks');

    // Before install, Details shows the permission it adds and the capability it asks for.
    await openDockFold(tester, 'details');
    expect(find.text('Execute code blocks'), findsOneWidget);
    expect(find.text('COMMAND.REGISTER'), findsNothing);
    expect(find.text('Install v1.2.0'), findsOneWidget);
    expect(find.text('about 500 million instructions'), findsOneWidget);

    await openInstallAccess(tester);
    await confirmInstallAccess(tester);
    await tester.pumpAndSettle();

    expect(installedPath, '/space/dock/modules/code-exec/install');
    // A module declaring a permission opens its role switches; see the role access card's doc.
    expect(find.text('Who can use it'), findsOneWidget);

    // Installed (disabled by default): the screen now offers enable/disable and uninstall, not "Install".
    expect(find.text('Install v1.2.0'), findsNothing);
    expect(find.text('Enabled'), findsOneWidget);
    expect(find.text('Uninstall'), findsOneWidget);
    await expireToasts(tester);
  });

  testWidgets(
    'an installed and enabled module with a command extension point shows '
    'a run panel that posts input and renders output',
    (tester) async {
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/space/dock/modules') {
          return _json([_indexEntry]);
        }
        if (path == '/space/dock/installed') {
          return _json([
            _installedRow(
              enabled: true,
              extensionPoints: [
                {
                  'kind': 'command',
                  'name': 'run',
                  'description': 'Runs a snippet.',
                  'permission': 'run',
                },
              ],
            ),
          ]);
        }
        if (path == '/space/dock/modules/code-exec') {
          return _json(_manifest());
        }
        if (path == '/modules/code-exec/commands/run' &&
            request.method == 'POST') {
          expect(jsonDecode(request.body)['input'], 'console.log(1)');
          return _json({'ok': true, 'output': '1'});
        }
        throw StateError(
          'unexpected request: ${request.method} ${request.url}',
        );
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      await _openModule(tester, 'Code Blocks');
      await openDockFold(tester, 'details');

      expect(find.text('Runs a snippet.'), findsOneWidget);

      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'console.log(1)');
      await tester.ensureVisible(find.text('Run'));
      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();

      expect(find.text('Result'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    },
  );

  testWidgets(
    'a 403 from running a command surfaces via AppErrorState, never a '
    'SnackBar',
    (tester) async {
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/space/dock/modules') {
          return _json([_indexEntry]);
        }
        if (path == '/space/dock/installed') {
          return _json([
            _installedRow(
              enabled: true,
              extensionPoints: [
                {
                  'kind': 'command',
                  'name': 'run',
                  'description': 'Runs a snippet.',
                  'permission': 'run',
                },
              ],
            ),
          ]);
        }
        if (path == '/space/dock/modules/code-exec') {
          return _json(_manifest());
        }
        if (path == '/modules/code-exec/commands/run' &&
            request.method == 'POST') {
          return _json({'error': 'insufficient permissions'}, 403);
        }
        throw StateError(
          'unexpected request: ${request.method} ${request.url}',
        );
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      await _openModule(tester, 'Code Blocks');
      await openDockFold(tester, 'details');

      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'console.log(1)');
      await tester.ensureVisible(find.text('Run'));
      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();

      expect(find.byType(AppErrorState), findsOneWidget);
      expect(find.textContaining('not allowed'), findsOneWidget);
      expect(errorToasts(tester), isEmpty);
    },
  );

  testWidgets(
    'a disabled module never shows a command panel even if it declares one',
    (tester) async {
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/space/dock/modules') {
          return _json([_indexEntry]);
        }
        if (path == '/space/dock/installed') {
          return _json([
            _installedRow(
              enabled: false,
              extensionPoints: [
                {
                  'kind': 'command',
                  'name': 'run',
                  'description': 'Runs a snippet.',
                  'permission': 'run',
                },
              ],
            ),
          ]);
        }
        if (path == '/space/dock/modules/code-exec') {
          return _json(_manifest());
        }
        throw StateError(
          'unexpected request: ${request.method} ${request.url}',
        );
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      await _openModule(tester, 'Code Blocks');

      expect(find.text('Runs a snippet.'), findsNothing);
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets(
    'a failed fetch surfaces through the persistent error state, never a '
    'SnackBar',
    (tester) async {
      final client = MockClient((request) async => http.Response('', 500));
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      expect(
        find.text('Could not reach the module marketplace.'),
        findsOneWidget,
      );
      expect(errorToasts(tester), isEmpty);
    },
  );
}
