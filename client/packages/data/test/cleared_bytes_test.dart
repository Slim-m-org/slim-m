// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a clear removes is gone from the file too, which a browser stores unencrypted.
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:slimm_data/data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a cleared draft is not left in the bytes of the database', () async {
    final dir = await Directory.systemTemp.createTemp('cleared-bytes');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db');
    final db = SlimmDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final store = MessageStore(db);
    const words = 'words of the person signing out';
    bool held() => latin1.decode(file.readAsBytesSync()).contains(words);

    await store.saveDraft('c1', words, now: 1);
    expect(held(), isTrue);
    await store.clear();

    expect(held(), isFalse);
  });
}
