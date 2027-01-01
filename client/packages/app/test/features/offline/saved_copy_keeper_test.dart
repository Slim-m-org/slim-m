// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The saved list is read quietly once after going live, not at each reconnect,
/// and an answer that lands after a sign-out is not kept.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/messages/providers/saved_messages_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';

import '../../support/offline_world.dart' show storedMessage;
import '../../support/wake_up_phone.dart';
import '../../support/wake_up_server.dart';

final _quiet = savedCopyRest + savedCopySpread;

http.Response _list() => http.Response(
  jsonEncode([
    {...storedMessage('kept', 'text-0', 3, 'keep me'), 'saved_at': 5},
  ]),
  200,
  headers: const {'content-type': 'application/json'},
);

void main() {
  testWidgets('one quiet read, and a reconnect adds none', (tester) async {
    final server = WakeUpServer(voiceChannels: 1)
      ..intercept = (request) async =>
          request.url.path == '/saved' ? _list() : null;
    final phone = await launchWakeUpPhone(tester, server);
    await phone.untilLive();
    expect(server.timesAsked('/saved'), 0);
    await phone.pass(_quiet + const Duration(seconds: 1));
    expect(server.timesAsked('/saved'), 1);
    final store = await phone.container.read(storeProvider.future);
    expect((await store.savedCopies()).single['content'], 'keep me');

    server.sockets.last.ends();
    await phone.pass(const Duration(seconds: 1));
    await phone.untilLive();
    await phone.pass(_quiet + const Duration(seconds: 1));
    expect(server.sockets.length, greaterThan(1));
    expect(server.timesAsked('/saved'), 1);

    phone.container.read(savedCopyKeeperProvider.notifier).changed();
    await phone.pass(_quiet + const Duration(seconds: 1));
    expect(server.timesAsked('/saved'), 2);
    await phone.close();
  });

  testWidgets('an answer after the sign-out leaves the store empty', (
    tester,
  ) async {
    final answer = Completer<http.Response>();
    final server = WakeUpServer(voiceChannels: 1)
      ..intercept = (request) async =>
          request.url.path == '/saved' ? await answer.future : null;
    final phone = await launchWakeUpPhone(tester, server);
    await phone.untilLive();
    final store = await phone.container.read(storeProvider.future);
    final open = phone.container.listen(savedMessagesProvider, (_, _) {});
    await phone.pass(const Duration(seconds: 1));
    expect(server.timesAsked('/saved'), 0);

    phone.container.read(sessionProvider).clear();
    await phone.pass(const Duration(seconds: 1));
    answer.complete(_list());
    await phone.pass(const Duration(seconds: 2));
    expect(phone.container.read(syncControllerProvider), SyncStatus.offline);
    expect(await store.savedCopies(), isEmpty);
    open.close();
    await phone.close();
  });
}
