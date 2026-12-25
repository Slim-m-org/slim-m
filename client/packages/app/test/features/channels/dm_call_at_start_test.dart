// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call already running when the app starts, in a conversation too far down
/// for the rail to build its row: `in_call` on the listing brings it in.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' hide Channel;
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// The oldest but one of twenty, so eight rows never reach it.
const _calling = 'dm-01';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Map<String, Object?> _dm(int i, {required bool flags}) {
  final id = 'dm-${i.toString().padLeft(2, '0')}';
  return {
    'channel_id': id,
    'user': {
      'id': 'peer-$i',
      'username': 'peer$i',
      'display_name': 'Peer $i',
      'created_at': 0,
    },
    'unread': 0,
    'created_at': i,
    if (flags && id == _calling) 'in_call': true,
  };
}

Future<Set<String>> _railAfterStart({required bool flags}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      storeProvider.overrideWith((ref) async => store),
      mockApiOverride((request) async {
        final path = request.url.path;
        if (path == '/dms') {
          return _json([for (var i = 0; i < 20; i++) _dm(i, flags: flags)]);
        }
        if (path == '/channels/$_calling/voice/roster') {
          return _json({
            'participants': [
              {'user_id': 'peer-1', 'display_name': 'Peer 1'},
            ],
          });
        }
        if (path == '/sync') return _json({'scopes': <Object>[]});
        if (path == '/channels' ||
            path == '/categories' ||
            path == '/read-states') {
          return _json(<Object>[]);
        }
        return http.Response('unavailable', 503);
      }),
    ],
  );
  addTearDown(container.dispose);
  await container.read(syncControllerProvider.notifier).start();
  final channels = await store.allChannels();
  return {for (final c in railDmsNow(container, channels)) c.id};
}

void main() {
  test('a conversation with a running call is listed from the start', () async {
    expect(await _railAfterStart(flags: true), contains(_calling));
  });

  test('a server without the flag lists the newest, as before', () async {
    final rail = await _railAfterStart(flags: false);

    expect(rail, isNot(contains(_calling)));
    expect(rail, hasLength(railDmRows));
  });
}
