// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every filter the audit log holds reaches the server, on the first page and the next.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_filter.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_log_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

void main() {
  test('all the filters go with both pages', () async {
    final seen = <Map<String, String>>[];
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          SessionStore(
            tokens: const TokenPair(
              userId: 'admin-1',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 9999999999999,
            ),
          ),
        ),
        mockApiOverride((request) async {
          seen.add(request.url.queryParameters);
          // A full page, so the controller offers another.
          return http.Response(
            jsonEncode([
              for (var id = 100; id > 100 - adminAuditPageSize; id--)
                {
                  'id': id,
                  'actor_id': 'u-1',
                  'action': 'channel.delete',
                  'target_id': 'c-1',
                  'detail': <String, Object>{},
                  'created_at': 0,
                },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    final provider = adminAuditLogControllerProvider(null);
    final held = container.listen(provider, (_, _) {});
    addTearDown(held.close);
    final controller = container.read(provider.notifier);
    await pumpEventQueue();
    seen.clear();

    await controller.setFilter(
      const AuditFilter(
        actorId: 'u-1',
        group: AuditGroup.channels,
        targetId: 'c-1',
        when: AuditWhen.yesterday,
        query: 'word',
      ),
    );
    await controller.loadMore();

    final filters = {
      'limit': '$adminAuditPageSize',
      'actor': 'u-1',
      'group': 'channels',
      'target': 'c-1',
      'q': 'word',
      'after_time': seen.first['after_time'],
      'before_time': seen.first['before_time'],
    };
    expect(filters.values, everyElement(isNotNull));
    expect(seen, [
      filters,
      {...filters, 'before': '${101 - adminAuditPageSize}'},
    ]);
  });
}
