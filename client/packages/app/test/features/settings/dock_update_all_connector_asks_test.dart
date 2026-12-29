// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Update all on a connector whose new version asks for something: decision
/// 0067 opens the same consent step a single update opens, for any new access.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/permissions.dart';

import '../../support/dock_update_world.dart';

const _held = Perm.viewChannel;
const _asked = Perm.viewChannel | Perm.sendMessages;
const _hostRun = {
  'image': 'ghcr.io/slim-m-org/jellyfin@sha256:0123456789abcdef',
  'egress': [
    {'host': 'jellyfin.lan', 'port': 8096},
  ],
  'egress_private': true,
  'volume': true,
  'limits': {'memory_mib': 64, 'volume_mib': 32},
};

/// Offers a connector that asks for [permissions], run by the host when
/// [hosted], and answers as the server does when the host run is not approved.
/// [running] is the sandbox the host was approved to run, null when it has none.
class _ConnectorWorld extends DockUpdateWorld {
  _ConnectorWorld({
    required this.permissions,
    this.hosted = false,
    this.running,
  }) : super([const DockUpdateMod('a', connector: _held)]);

  final int permissions;
  final bool hosted;
  final Map<String, Object>? running;
  final refusals = <String>[];

  @override
  Future<http.Response> handle(http.Request request) async {
    if (request.url.path == '/space/dock/modules/a/host-run') {
      return http.Response(
        jsonEncode(
          running == null
              ? {'error': 'this connector is not run by the host'}
              : {...running!, 'state': 'running'},
        ),
        running == null ? 404 : 200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.method != 'GET' && hosted) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['approved_host_run'] == null) {
        refusals.add('approved_host_run is missing');
        return http.Response(
          jsonEncode({
            'error':
                'this connector asks to be run by the host, which this app '
                'cannot show; update the app',
          }),
          400,
          headers: {'content-type': 'application/json'},
        );
      }
    }
    final answer = await super.handle(request);
    if (request.method != 'GET' ||
        request.url.path != '/space/dock/modules/a') {
      return answer;
    }
    final manifest = jsonDecode(answer.body) as Map<String, dynamic>;
    manifest['connector'] = {
      'permissions': permissions,
      if (hosted) 'host_run': _hostRun,
    };
    return http.Response(
      jsonEncode(manifest),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  eachDockUpdateSize('a connector the host runs is never sent unapproved', (
    tester,
    size,
  ) async {
    final world = _ConnectorWorld(
      permissions: _held,
      hosted: true,
      running: _hostRun,
    );
    await openDockUpdateWorld(tester, world, size);
    await tapDock(tester, 'Update all');

    expect(world.refusals, isEmpty);
    expect(world.installs, ['a'], reason: 'nothing new, so nothing is asked');
    expect(world.bodies.single['approved_host_run'], {
      'egress': _hostRun['egress'],
      'egress_private': true,
    });
  });

  final widened = <String, Map<String, Object>?>{
    'a new host to reach': {..._hostRun, 'egress': <Object>[]},
    'the home network': {..._hostRun, 'egress_private': false},
    'a data folder': {..._hostRun, 'volume': false},
    'more memory': {
      ..._hostRun,
      'limits': {'memory_mib': 32, 'volume_mib': 32},
    },
    'to start running on the host': null,
  };
  for (final MapEntry(key: what, value: running) in widened.entries) {
    eachDockUpdateSize('a connector asking for $what opens the consent step', (
      tester,
      size,
    ) async {
      final world = _ConnectorWorld(
        permissions: _held,
        hosted: true,
        running: running,
      );
      await openDockUpdateWorld(tester, world, size);
      await tapDock(tester, 'Update all');

      expect(world.installs, isEmpty);
      await tapDock(tester, 'Skip');
      expect(world.installs, isEmpty);
      expect(find.textContaining('Skipped Mod a'), findsOneWidget);
    });
  }

  eachDockUpdateSize('a connector asking for more opens the consent step', (
    tester,
    size,
  ) async {
    final world = _ConnectorWorld(permissions: _asked);
    await openDockUpdateWorld(tester, world, size);
    await tapDock(tester, 'Update all');

    expect(world.installs, isEmpty, reason: 'nothing before the admin agrees');
    expect(find.text('Update Mod a?'), findsOneWidget);
    await tapDock(tester, 'Update');
    expect(world.bodies.single['approved_connector_permissions'], _asked);
  });
}
