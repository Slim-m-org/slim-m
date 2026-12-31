// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A module page on the snapshot router, and what the server answers about modules.
library;

import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_module_screen.dart';

final dockModuleFixtureRoute = GoRoute(
  path: Routes.adminDockModulePattern,
  pageBuilder: (context, state) => modalPage(
    context,
    DockModuleScreen(moduleId: state.pathParameters['moduleId']!),
  ),
);

final _sha = 'a' * 64;

/// What the fixture server answers under `/space/dock`, or null for every
/// path it has no module data for. One installed, enabled module, so the
/// detail and the module tabs show a real state rather than an error.
Object? dockFixtureBody(String path) => switch (path) {
  '/space/dock/modules' => [
    {
      'id': 'code-exec',
      'name': 'Code Blocks',
      'version': '0.3.0',
      'summary': 'Run code snippets in a channel and post the output.',
    },
  ],
  '/space/dock/modules/code-exec' => {
    'id': 'code-exec',
    'name': 'Code Blocks',
    'version': '0.3.0',
    'summary': 'Run code snippets in a channel and post the output.',
    'author': 'slim-m',
    'artifact': {
      'kind': 'wasm',
      'path': 'modules/code-exec/0.3.0/module.wasm',
      'sha256': _sha,
    },
    'runtime': {
      'backend': 'wasm',
      'limits': {'memory_mb': 32, 'wall_ms': 1000, 'fuel': 100000000},
    },
    'permissions': [
      {
        'key': 'run',
        'name': 'Run code',
        'description': 'Run a snippet from a message.',
      },
    ],
    'capabilities': <String>[],
    'extension_points': [
      {'kind': 'code_runner', 'name': 'Code Blocks', 'permission': 'run'},
    ],
  },
  '/space/dock/installed' => [
    {
      'id': 'code-exec',
      'name': 'Code Blocks',
      'version': '0.3.0',
      'artifact_sha256': _sha,
      'approved_capabilities': <String>[],
      'extension_points': <Object>[],
      'enabled': true,
      'installed_at': 1000,
    },
  ],
  _ => null,
};
