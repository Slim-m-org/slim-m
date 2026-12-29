// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reconnect may have missed frames, so what was read once is asked for again.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_channel_access.dart';
import 'package:slimm_app/src/features/settings/providers/space_settings.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

import '../support/fake_api.dart';

void main() {
  final cases = <(String, ProviderListenable<AsyncValue<Object?>>, String)>[
    ('bots', botsProvider, '/bots'),
    ('webhooks', webhooksProvider, '/webhooks'),
    (
      'the channels hidden from a member',
      memberHiddenChannelsProvider('m1'),
      '/members/m1/hidden-channels',
    ),
    ('the Space settings', spaceSettingsProvider, '/space/settings'),
  ];

  for (final (name, provider, path) in cases) {
    test('$name are read again after a reconnect', () async {
      final asked = <String>[];
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWithValue(
            api.SessionStore(
              tokens: const api.TokenPair(
                userId: 'admin',
                accessToken: 'access',
                refreshToken: 'refresh',
                accessExpiresAt: 0,
              ),
            ),
          ),
          liveEventsProvider.overrideWithValue(const Stream.empty()),
          mockApiOverride((request) async {
            asked.add(request.url.path);
            return http.Response('{}', 404);
          }),
        ],
      );
      addTearDown(container.dispose);
      container.listen(provider, (_, _) {});
      await pumpEventQueue();
      int reads() => asked.where((p) => p.endsWith(path)).length;
      expect(reads(), 1, reason: asked.toString());

      container.read(syncResyncProvider.notifier).state++;
      await pumpEventQueue();
      expect(reads(), 2);
    });
  }
}
