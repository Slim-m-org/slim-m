// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server holding a populated permissions grid: the `@everyone` column and
/// two members, each with a mix of allow and deny.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider;
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_fixture_data.dart';

/// Serves [_overwrites] for `#general` and the fixture's own answers otherwise.
final permissionsGridOverride = apiProvider.overrideWith(_populatedGrid);

/// The same grid with [username] as the whole name of the long-named member.
Override permissionsGridNaming(String username) =>
    apiProvider.overrideWith((ref) => _populatedGrid(ref, renamedTo: username));

final _overwrites = {
  'overwrites': [
    {
      'kind': 'role',
      'id': 'role-everyone',
      'allow': Perm.viewChannel | Perm.sendMessages,
      'deny': Perm.mentionEveryone,
    },
    {
      'kind': 'member',
      'id': 'user-ada',
      'allow': Perm.attachFiles | Perm.addReactions,
      'deny': 0,
    },
    {
      'kind': 'member',
      'id': 'user-long-name',
      'allow': 0,
      'deny': Perm.sendMessages | Perm.createInvite,
    },
  ],
};

api.SlimmApi _populatedGrid(Ref ref, {String? renamedTo}) =>
    testApi((request) async {
      final body = switch (request.url.path) {
        '/channels/c-general/overwrites' => _overwrites,
        '/channels/c-general/permissions' => {'permissions': Perm.sendMessages},
        _ => null,
      };
      if (body == null) {
        final answer = await fixtureResponse(request);
        if (renamedTo == null || !request.url.path.endsWith('/members')) {
          return answer;
        }
        return http.Response(
          answer.body.replaceAll(
            'Christoph Bartholomew Fitzgerald-Huang III',
            renamedTo,
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    }, session: ref.watch(sessionProvider));
