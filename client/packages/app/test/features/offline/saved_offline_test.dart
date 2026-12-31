// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The saved list is kept: shown at once, said to be a copy when the server
/// cannot be asked, and replaced by the server's answer.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/messages/widgets/saved_messages_sheet.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';

import '../../support/offline_world.dart';

const _note = 'Offline copy. Removing needs a connection.';

Map<String, Object?> _saved(String id, String content) => {
  ...storedMessage(id, 'c-general', 9, content),
  'saved_at': 5,
};

Future<OfflineApp> _open(WidgetTester tester, OfflineServer server) async {
  final app = OfflineApp(server);
  await app.boot(tester, size: const Size(1280, 800));
  final store = await app.container.read(storeProvider.future);
  await store.replaceSavedCopies([_saved('old', 'kept from last time')]);
  await tester.pump(const Duration(seconds: 1));
  unawaited(showSavedMessagesSheet(tester.element(find.text('random'))));
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
  return app;
}

void main() {
  testWidgets('a hanging server: the copy at once, then said to be one', (
    tester,
  ) async {
    final app = await _open(tester, OfflineServer());
    expect(
      find.text('kept from last time', findRichText: true),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 50));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(_note), findsOneWidget);
    expect(
      find.text('kept from last time', findRichText: true),
      findsOneWidget,
    );
    await app.close(tester);
  });

  testWidgets('the server answer replaces the copy', (tester) async {
    final server = OfflineServer(ServerMood.healthy)
      ..extra['/saved'] = (_) => http.Response(
        jsonEncode([_saved('new', 'saved on another device')]),
        200,
        headers: const {'content-type': 'application/json'},
      );
    final app = await _open(tester, server);

    expect(
      find.text('saved on another device', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('kept from last time', findRichText: true), findsNothing);
    final store = await app.container.read(storeProvider.future);
    final kept = await store.savedCopies();
    expect(kept.map((entry) => entry['id']), ['new']);
    await app.close(tester);
  });
}
