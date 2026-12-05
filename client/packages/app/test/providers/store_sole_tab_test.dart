// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Only the sole live tab may call another run's pending sends abandoned, or
/// discard the upload sessions a dead run left on the server.
library;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

class _Kept implements UploadSessionStore {
  _Kept(this.ids);

  List<String> ids;

  @override
  Future<List<String>> read() async => ids;

  @override
  Future<void> write(List<String> ids) async => this.ids = List.of(ids);
}

/// The upload sessions the store's opening discarded, from one a dead run left.
Future<List<String>> _discardedAtOpen({required bool sole}) async {
  final discarded = <String>[];
  final left = newUuidV7();
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => db),
      soleTabClaimProvider.overrideWithValue((_) async => sole),
      apiProvider.overrideWith((ref) {
        final api = testApi((request) async {
          if (request.method == 'DELETE') discarded.add(request.url.path);
          return http.Response('', 204);
        });
        api.link.uploadLedger.persistIn(_Kept([left]));
        return api;
      }),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(db.close);
  await container.read(storeProvider.future);
  for (var turn = 0; turn < 20; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
  return discarded;
}

Future<MessageStore> _openStore({required bool sole}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => db),
      soleTabClaimProvider.overrideWithValue((_) async => sole),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(db.close);
  await MessageStore(db).addPending(
    id: 'local-1',
    channelId: 'chan-1',
    authorId: 'user-1',
    content: 'in flight',
  );
  return container.read(storeProvider.future);
}

void main() {
  test('a second tab leaves the first tab pending sends pending', () async {
    final store = await _openStore(sole: false);

    final row = (await store.watchChannel('chan-1').first).single;
    expect(row.pending, isTrue);
    expect(row.failed, isFalse);
  });

  test('only the sole tab discards the uploads a dead run left', () async {
    expect(await _discardedAtOpen(sole: false), isEmpty);
    expect(await _discardedAtOpen(sole: true), hasLength(1));
  });

  test('the sole tab still fails what a dead run left pending', () async {
    final store = await _openStore(sole: true);

    final row = (await store.watchChannel('chan-1').first).single;
    expect(row.pending, isFalse);
    expect(row.failed, isTrue);
  });
}
