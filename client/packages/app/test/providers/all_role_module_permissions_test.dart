// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The module access card summarizes every role, so its grants must come in
/// one request however many roles the Space has.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _roleCount = 30;

Map<String, dynamic> _role(int i) => {
  'id': 'r$i',
  'name': 'role $i',
  'permissions': 0,
  'is_everyone': i == 0,
  'mentionable': false,
  'created_at': 1000,
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

ProviderContainer _container(MockClient client) {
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
  addTearDown(container.dispose);
  return container;
}

Future<Map<String, List<api.GrantedModulePermission>>> _read(
  ProviderContainer container,
) {
  final sub = container.listen(allRoleModulePermissionsProvider, (_, _) {});
  addTearDown(sub.close);
  return container.read(allRoleModulePermissionsProvider.future);
}

void main() {
  test('thirty roles are read in one request', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/roles/module-permission-grants') {
        return _json([
          {'role_id': 'r3', 'module_id': 'game-of-life', 'perm_key': 'play'},
          {'role_id': 'r3', 'module_id': 'game-of-life', 'perm_key': 'edit'},
          {'role_id': 'r7', 'module_id': 'game-of-life', 'perm_key': 'play'},
        ]);
      }
      return _json({'error': 'unexpected'}, 500);
    });

    final grants = await _read(_container(client));

    expect(paths, ['/roles/module-permission-grants']);
    expect(grants.keys, unorderedEquals(['r3', 'r7']));
    expect(grants['r3']!.map((g) => g.permKey), ['play', 'edit']);
  });

  test('an older server without the route is read role by role', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      paths.add(path);
      if (path == '/roles/module-permission-grants') {
        return _json({'error': 'not found'}, 404);
      }
      if (path == '/roles') {
        return _json([for (var i = 0; i < _roleCount; i++) _role(i)]);
      }
      if (path == '/roles/r3/module-permissions') {
        return _json([
          {'module_id': 'game-of-life', 'perm_key': 'play'},
        ]);
      }
      if (path.endsWith('/module-permissions')) return _json(<Object>[]);
      return _json({'error': 'unexpected'}, 500);
    });

    final grants = await _read(_container(client));

    expect(
      paths.where((p) => p.endsWith('/module-permissions')),
      hasLength(30),
    );
    expect(grants['r3']!.single.permKey, 'play');
    expect(grants['r0'], isEmpty);
  });
}
