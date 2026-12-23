// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser databases a sweep is offered: both kinds of storage, and only names the app made up.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';
import 'package:web/web.dart' as web;

const _indexed = 'slimm-0193f2c4-7a10-7b3e-9f00-0123456789ab';
const _private = 'slimm-0193f2c4-7a10-7b3e-9f00-ba9876543210';

Future<void> _makeIndexed(String name) {
  final made = Completer<void>();
  final request = web.window.indexedDB.open(name, 1);
  request.onsuccess = ((web.Event _) {
    (request.result! as web.IDBDatabase).close();
    made.complete();
  }).toJS;
  request.onerror =
      ((web.Event _) => made.completeError(StateError(name))).toJS;
  return made.future;
}

void main() {
  test('lists generated names from IndexedDB and private storage', () async {
    for (final name in [_indexed, 'slimm', 'slimm-backup']) {
      await _makeIndexed(name);
    }
    final root = await web.window.navigator.storage.getDirectory().toDart;
    final drift = await root
        .getDirectoryHandle(
          'drift_db',
          web.FileSystemGetDirectoryOptions(create: true),
        )
        .toDart;
    for (final name in [_private, 'slimm']) {
      await drift
          .getDirectoryHandle(
            name,
            web.FileSystemGetDirectoryOptions(create: true),
          )
          .toDart;
    }

    expect(
      await generatedDatabaseFiles(),
      unorderedEquals(['$_indexed.sqlite', '$_private.sqlite']),
    );
  });
}
