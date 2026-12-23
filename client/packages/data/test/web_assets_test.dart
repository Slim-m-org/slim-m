// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The worker's URL changes exactly when the worker does, so two builds with
/// the same worker file share one worker in one browser.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/src/connection/web_assets.dart';

void main() {
  final script = File('../app/tool/fetch_web_assets.sh').readAsStringSync();
  String pinned(String name) =>
      RegExp('^$name=([0-9a-f]{64})\$', multiLine: true)
          .firstMatch(script)!
          .group(1)!;

  test('each file is keyed on the digest the build fetches', () {
    expect(driftWorkerDigest, hasLength(12));
    expect(pinned('DRIFT_SHA'), startsWith(driftWorkerDigest));
    expect('$driftWorkerUri', 'drift_worker.js?v=$driftWorkerDigest');

    expect(sqliteWasmDigest, hasLength(12));
    expect(pinned('SQLITE3_SHA'), startsWith(sqliteWasmDigest));
    expect('$sqliteWasmUri', 'sqlite3.wasm?v=$sqliteWasmDigest');
  });

  group('before a worker opens the database', () {
    test('both of its files are downloaded to the end', () async {
      final asked = <Uri>[];
      final wasm = Completer<void>();
      var done = false;

      final caching = cacheDatabaseFiles((file) async {
        asked.add(file);
        if (file == sqliteWasmUri) await wasm.future;
      }, lastTry: false)
          .then((_) => done = true);
      await pumpEventQueue();
      expect(asked, unorderedEquals([driftWorkerUri, sqliteWasmUri]));
      expect(done, isFalse, reason: 'a worker would wait for the download too');

      wasm.complete();
      await caching;
      expect(done, isTrue);
    });

    test('a lost download is tried again, until the last try goes on without',
        () async {
      Future<void> lost(Uri file) async => throw StateError('no network');

      await expectLater(
        cacheDatabaseFiles(lost, lastTry: false),
        throwsStateError,
      );
      await cacheDatabaseFiles(lost, lastTry: true);
    });
  });
}
