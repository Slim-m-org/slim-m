// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `imported_people.changed` reads held names and open channels again, once for
/// a whole burst of frames.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/channels/providers/mounted_channels.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/imported_people_refresh.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../support/quick_reconnect.dart';
import '../support/sync_harness.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, Object?> _profile(String name) => {
  'id': 'old',
  'username': 'old',
  'display_name': name,
  'created_at': 0,
};

Future<void> _untilLive(ProviderContainer container, {bool live = true}) async {
  for (var i = 0; i < 200; i++) {
    if ((container.read(syncControllerProvider) == SyncStatus.live) == live) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('a burst of copied-people frames is one read', (tester) async {
    importedPeopleSettle = const Duration(milliseconds: 100);
    addTearDown(() => importedPeopleSettle = const Duration(seconds: 1));
    var name = 'Real Name';
    var lookups = 0;
    var pages = 0;
    final db = SlimmDatabase(NativeDatabase.memory());
    final store = MessageStore(db);
    final server = (await tester.runAsync(SyncTestServer.start))!;
    await tester.pump();
    final router = RestRouter()
      ..on('GET', '/users', (_) {
        lookups++;
        return jsonResponse([_profile(name)]);
      })
      ..on('GET', '/channels/c1/messages', (_) {
        pages++;
        return jsonResponse(<Object>[]);
      })
      ..on('POST', '/sync', (_) => jsonResponse({'scopes': <dynamic>[]}))
      ..on(
        'POST',
        '/auth/ws-ticket',
        (_) => jsonResponse({'ticket': 'tix', 'expires_at': 0}),
      );
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore()),
        storeProvider.overrideWith((ref) async => store),
        quickReconnect,
        apiProvider.overrideWith((ref) {
          final client = SlimmApi(
            baseUrl: server.baseUrl,
            session: ref.watch(sessionProvider),
            httpClient: router.build(),
          );
          ref.onDispose(client.close);
          return client;
        }),
      ],
    );
    await tester.pumpWidget(const SizedBox.shrink());
    String? shown() =>
        container.read(batchProfilesControllerProvider)['old']?.displayName;

    await tester.runAsync(() async {
      container.read(syncControllerProvider.notifier);
      container.read(sessionProvider).set(_tokens);
      await _untilLive(container);
      container.read(mountedChannelsProvider).register('c1');
      await container.read(batchProfilesControllerProvider.notifier).resolve([
        'old',
      ]);
    });
    expect(shown(), 'Real Name');
    final (lookupsBefore, pagesBefore) = (lookups, pages);

    name = 'Discord member';
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        server.pushEvent({'type': 'imported_people.changed'});
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    expect(shown(), 'Discord member');
    expect((lookups - lookupsBefore, pages - pagesBefore), (1, 1));

    container.dispose();
    await tester.pump();
    await tester.runAsync(server.close);
    await db.close();
  });
}
