// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A tap on a notification for a place this device has not stored yet (a
/// thread, which no channel list names) opens on the account that can see it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/push/providers/notification_tap_router.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

/// The thread lives on the second server; the first gives the masked answer of
/// `http/threads.rs`, the same for a missing channel and one that is no thread.
http.Response _answer(http.Request request) {
  final path = request.url.path;
  final knows = request.url.host == 'second.example';
  if (path.endsWith('/thread-parent')) {
    return http.Response(
      jsonEncode({
        if (knows && path == '/channels/t9/thread-parent') ...{
          'parent_channel_id': 'cb',
          'parent_channel_name': 'beta',
          'parent_message_id': 'm1',
          'parent_content': 'hello',
        },
        'parent_deleted': false,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  if (path == '/dms') {
    return http.Response(
      jsonEncode([
        if (knows)
          {
            'channel_id': 'd9',
            'user': {
              'id': 'u9',
              'username': 'cy',
              'display_name': 'Cy',
              'created_at': 0,
            },
            'unread': 1,
            'created_at': 0,
          },
      ]),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  final seen = knows && path.startsWith('/channels/t9');
  return seen
      ? http.Response('{}', 200)
      : http.Response('{"error":"insufficient permissions"}', 403);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  var silent = false;
  tearDown(() {
    silent = false;
    return h.dispose();
  });

  Future<void> bootTwo() async {
    h = AccountHarness(
      extraOverrides: [
        apiProvider.overrideWith((ref) {
          final built = api.SlimmApi(
            baseUrl: ref.watch(serverUrlProvider),
            session: ref.watch(sessionProvider),
            httpClient: MockClient((r) async {
              // The first server can be made to never answer.
              if (silent && r.url.host == 'first.example') {
                await Completer<void>().future;
              }
              return _answer(r);
            }),
          );
          ref.onDispose(built.close);
          return built;
        }),
      ],
    );
    await h.seed(_a, user: 'ann', active: true);
    await h.seed(_b, user: 'bea');
    await h.boot();
    final store = await h.host
        .runtimeFor(_b)!
        .container
        .read(storeProvider.future);
    await store.upsertChannels([
      const api.Channel(id: 'cb', name: 'beta', kind: 'text', createdAt: 0),
    ]);
  }

  test('control: a listed channel opens on its own account', () async {
    await bootTwo();
    await openChannelOnOwner(h.host, 'cb');
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _b);
  });

  test('a thread opens on the account whose server has it', () async {
    await bootTwo();
    await openChannelOnOwner(h.host, 't9');
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _b);
  });

  test('a conversation not stored yet opens where it is', () async {
    await bootTwo();
    await openChannelOnOwner(h.host, 'd9');
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _b);
  });

  test('a server that does not answer holds nothing up', () async {
    await bootTwo();
    silent = true;
    await openChannelOnOwner(h.host, 't9').timeout(const Duration(seconds: 2));
    await pumpEventQueueTimes();
    expect(h.host.active!.account!.origin, _b);
  });
}
