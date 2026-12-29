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
class _ConnectorWorld extends DockUpdateWorld {
  _ConnectorWorld({required this.permissions, this.hosted = false})
    : super([const DockUpdateMod('a', connector: _held)]);

  final int permissions;
  final bool hosted;
  final refusals = <String>[];

  @override
  Future<http.Response> handle(http.Request request) async {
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
    final world = _ConnectorWorld(permissions: _held, hosted: true);
    await openDockUpdateWorld(tester, world, size);
    await tapDock(tester, 'Update all');

    expect(world.refusals, isEmpty);
  });

  eachDockUpdateSize('a connector asking for more opens the consent step', (
    tester,
    size,
  ) async {
    final world = _ConnectorWorld(permissions: _asked);
    await openDockUpdateWorld(tester, world, size);
    await tapDock(tester, 'Update all');

    expect(world.installs, isEmpty, reason: 'nothing before the admin agrees');
    expect(find.text('Update Mod a?'), findsOneWidget);
  });
}
