// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An older build that opens this cache (a zip copy beside the setup install)
/// stamps its own lower schema version but keeps the newer columns. The next
/// open by a current build must upgrade past them instead of failing every
/// query with "duplicate column name". A browser tab closed during its first
/// open leaves the tables with no version at all, which has to open too.
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/src/database.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> _currentCacheStampedAs(File file, int version) async {
  final db = SlimmDatabase(NativeDatabase(file));
  await db.into(db.channels).insert(
        ChannelsCompanion.insert(
          id: 'chan-1',
          name: 'general',
          kind: 'text',
          createdAt: 900,
        ),
      );
  await db.customStatement('PRAGMA user_version = $version');
  await db.close();
}

void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('slimm-downgraded-stamp');
    file = File('${dir.path}/slimm.sqlite');
  });

  tearDown(() => dir.delete(recursive: true));

  test('a creation an older build never finished is finished by this one',
      () async {
    await _currentCacheStampedAs(file, 0);
    final raw = sqlite3.open(file.path)
      ..execute('ALTER TABLE channels DROP COLUMN voice_enabled')
      ..execute('DROP INDEX messages_failed')
      ..execute('DROP TABLE pending_attachments');
    raw.close();

    final db = SlimmDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db
        .update(db.channels)
        .write(const ChannelsCompanion(voiceEnabled: Value(true)));
    expect((await db.select(db.channels).getSingle()).voiceEnabled, isTrue);
    expect(await db.select(db.pendingAttachments).get(), isEmpty);
    final indexes = await db
        .customSelect(
            "SELECT 1 FROM sqlite_master WHERE name = 'messages_failed'")
        .get();
    expect(indexes, hasLength(1));
  });

  test('saved copies an older build could not clear at sign-out are gone',
      () async {
    final db = SlimmDatabase(NativeDatabase(file));
    await db.into(db.savedCopies).insert(
          SavedCopiesCompanion.insert(
            messageId: 'm',
            channelId: 'c',
            savedAt: 1,
            body: '{}',
          ),
        );
    await db.customStatement('PRAGMA user_version = 41');
    await db.close();

    final again = SlimmDatabase(NativeDatabase(file));
    addTearDown(again.close);
    expect(await again.select(again.savedCopies).get(), isEmpty);
  });

  for (final stamped in [41, 23, 21, 11, 0]) {
    test('a current cache stamped back to v$stamped opens and keeps its rows',
        () async {
      await _currentCacheStampedAs(file, stamped);
      final db = SlimmDatabase(NativeDatabase(file));
      addTearDown(db.close);
      final row = await db.select(db.channels).getSingle();
      expect(row.name, 'general');
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.read<int>('user_version'), db.schemaVersion);
    });
  }
}
