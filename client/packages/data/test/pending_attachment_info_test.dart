// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A queued send remembers what its files were, so Edit can rebuild the chips.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import 'generated/schema.dart';
import 'package:drift_dev/api/migrations_native.dart';

void main() {
  test('filename, type, size and spoiler survive the pending row', () async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = MessageStore(db);
    await store.addPending(
      id: 'm1',
      channelId: 'c1',
      authorId: 'me',
      content: 'files',
      attachmentIds: ['aa', 'bb'],
      spoilerIds: ['bb'],
      attachmentInfo: const [
        api.Attachment(
            id: 'aa',
            filename: 'a.pdf',
            contentType: 'application/pdf',
            size: 10),
        api.Attachment(
            id: 'bb', filename: 'b.png', contentType: 'image/png', size: 20),
      ],
    );

    final info = await store.pendingAttachmentInfo('m1');

    expect([for (final a in info) a.filename], ['a.pdf', 'b.png']);
    expect(info.last.contentType, 'image/png');
    expect(info.last.size, 20);
    expect([for (final a in info) a.spoiler], [false, true]);
  });

  test('a send without recorded info reads back empty', () async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = MessageStore(db);
    await store.addPending(
      id: 'm1',
      channelId: 'c1',
      authorId: 'me',
      content: 'files',
      attachmentIds: ['aa'],
    );

    expect(await store.pendingAttachmentInfo('m1'), isEmpty);
  });

  test('v35 upgrades to the schema with the info column', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final schema = await verifier.schemaAt(35);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });
}
