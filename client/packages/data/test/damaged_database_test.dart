// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A damaged browser database is replaced once instead of failing on every
/// retry, drafts and unsent messages come along, and nothing else clears one.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show LazyDatabase;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:slimm_data/data.dart';
import 'package:slimm_data/src/connection/database_damage.dart';
import 'package:sqlite3/sqlite3.dart';

const _noWait = [Duration.zero, Duration.zero, Duration.zero];

void main() {
  late Directory dir;
  late File file;
  late List<DatabaseResetReason> resets;
  late int opened;
  late int cleared;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('damaged-database-');
    file = File(p.join(dir.path, 'cache.sqlite'));
    resets = [];
    opened = 0;
    cleared = 0;
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<SlimmDatabase> open() => openAnsweringDatabase(
        ({required lastTry}) async {
          opened++;
          return NativeDatabase(file);
        },
        retryAfter: _noWait,
        clearDamaged: () async {
          cleared++;
          file.deleteSync();
        },
        onReset: resets.add,
      );

  Future<void> seed() async {
    final db = SlimmDatabase(NativeDatabase(file));
    final store = MessageStore(db);
    await store.saveDraft('chan-1', 'half a thought', now: 1);
    await store.addPending(
      id: 'local-1',
      channelId: 'chan-1',
      authorId: 'user-1',
      content: 'never sent',
      attachmentIds: ['file-1'],
    );
    await db.close();
  }

  /// Scribbles over the page [table] starts at, as pages from two copies mixed do.
  void damage(String table) {
    final raw = sqlite3.open(file.path);
    final page = raw.select(
      'SELECT rootpage FROM sqlite_master WHERE name = ?',
      [table],
    ).single['rootpage'] as int;
    final size = raw.select('PRAGMA page_size').single.values.first as int;
    raw.close();
    final bytes = file.openSync(mode: FileMode.append)
      ..setPositionSync((page - 1) * size)
      ..writeFromSync(Uint8List(size)..fillRange(0, size, 0xAB));
    bytes.closeSync();
  }

  test('damage in what the server holds costs no draft and no send', () async {
    await seed();
    damage('channels');

    final db = await open();
    addTearDown(db.close);
    final store = MessageStore(db);

    expect(await store.drafts(), {'chan-1': 'half a thought'});
    expect((await store.watchChannel('chan-1').first).single.content,
        'never sent');
    final files = await db.select(db.pendingAttachments).get();
    expect(files.single.attachmentIds, ['file-1']);
    expect(resets, [DatabaseResetReason.damagedKeptUnsent]);
    expect((opened, cleared), (2, 1), reason: 'damage is not worth a retry');
  });

  test('a draft that cannot be read is reported as lost', () async {
    await seed();
    damage('channel_drafts');

    final db = await open();
    addTearDown(db.close);

    expect(await MessageStore(db).drafts(), isEmpty);
    expect(resets, [DatabaseResetReason.unreadable]);
    expect(await MessageStore(db).unsentCount(), 1);
  });

  test('a file that is no database at all is replaced', () async {
    file.writeAsBytesSync(Uint8List(8192)..fillRange(0, 8192, 0xAB));

    final db = await open();
    addTearDown(db.close);

    expect(resets, [DatabaseResetReason.unreadable]);
    expect(cleared, 1);
  });

  test('a sound file is neither cleared nor reported', () async {
    await seed();
    final db = await open();
    addTearDown(db.close);

    expect((opened, cleared), (1, 0));
    expect(resets, isEmpty);
  });

  test('a failure that is not damage never clears the file', () async {
    await expectLater(
      openAnsweringDatabase(
        ({required lastTry}) async =>
            LazyDatabase(() => throw StateError('the download was lost')),
        retryAfter: _noWait,
        clearDamaged: () async => cleared++,
        onReset: resets.add,
      ),
      throwsA(isA<StateError>()),
    );
    expect(cleared, 0);
    expect(resets, isEmpty);
  });

  test('a database another tab still has is kept, and that is said', () async {
    await seed();
    damage('channels');

    await expectLater(
      openAnsweringDatabase(
        ({required lastTry}) async => NativeDatabase(file),
        retryAfter: _noWait,
        clearDamaged: () async => throw const DatabaseInUseByOtherTab('busy'),
        onReset: resets.add,
      ),
      throwsA(isA<DatabaseInUseByOtherTab>()),
    );
    expect(file.existsSync(), isTrue);
    expect(resets, isEmpty);
  });

  test('damage is recognised through the worker too', () async {
    await seed();
    damage('channels');
    final worker = DriftIsolate.inCurrent(() => NativeDatabase(file));
    final db = SlimmDatabase(await worker.connect());
    addTearDown(worker.shutdownAll);

    final error = await db
        .customSelect('SELECT * FROM channels')
        .get()
        .then<Object?>((_) => null, onError: (Object e) => e);

    expect(error, isA<DriftRemoteException>());
    expect(isDatabaseDamage(error!), isTrue);
  });

  test('a lock, a full disk and a lost download are not damage', () {
    for (final code in [5, 6, 10, 13, 14, 522]) {
      final error = SqliteException(extendedResultCode: code, message: 'no');
      expect(isDatabaseDamage(error), isFalse, reason: '$code');
    }
    expect(isDatabaseDamage(StateError('HTTP status code is not ok')), isFalse);
    expect(
      isDatabaseDamage(
        SqliteException(extendedResultCode: 267, message: 'vtab'),
      ),
      isTrue,
      reason: 'an extended code counts as the code it extends',
    );
  });
}
