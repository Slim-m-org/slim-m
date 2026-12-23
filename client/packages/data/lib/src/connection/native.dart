// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The native backend: SQLite3 Multiple Ciphers through `dart:ffi`, in one
/// encrypted file under the application support directory.
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'account_database_files.dart';
import 'database_file_claim_native.dart';
import 'database_hold.dart';
import 'database_key.dart';
import 'encrypted_database.dart' show applyConnectionTuning, applyDatabaseKey;
import 'open_recovery.dart';

/// The file name is part of the contract with anyone debugging a user's
/// install, so it is fixed here rather than derived.
const slimmDatabaseFileName = 'slimm.sqlite';

/// Opens the on-disk database backing the local cache, encrypted with the key
/// in [keys].
///
/// [fileName] picks a different file for a further account; the default is
/// the one every install has used.
///
/// [onReset] is told when the cache had to be cleared because its key was
/// lost, so the app can say the data is being fetched again. Throws
/// [LocalDatabaseKeyUnavailable] when the key store cannot be reached.
/// [lastTry] matters only to the browser backend.
///
/// Runs sqlite3 on a background isolate: every query on the platform that
/// ships to users therefore stays off the frame-building isolate.
Future<QueryExecutor> openSlimmDatabase({
  required DatabaseKeyStore keys,
  String? directoryPath,
  String? fileName,
  void Function(DatabaseResetReason reason)? onReset,
  bool lastTry = true,
}) async {
  final directory =
      directoryPath ?? (await getApplicationSupportDirectory()).path;
  final file = File(p.join(directory, fileName ?? slimmDatabaseFileName));
  final prepared = await prepareOpenableDatabase(file: file, keys: keys);
  final reset = prepared.reset;
  if (reset != null) onReset?.call(reset);
  final key = prepared.key;
  return NativeDatabase.createInBackground(
    file,
    setup: (db) {
      applyDatabaseKey(db, key);
      applyConnectionTuning(db);
    },
  );
}

/// What the app and SQLite can leave beside a database, the database itself last so an interrupted delete is found again.
const _besideDatabase = [
  '.encrypting-wal',
  '.encrypting-shm',
  '.encrypting-journal',
  '.encrypting',
  '.corrupt',
  '.unopenable',
  '-wal',
  '-shm',
  '-journal',
  '',
  '.lock',
];

/// Windows can hold a file for a moment after it was closed.
const _deleteRetries = [
  Duration.zero,
  Duration(milliseconds: 200),
  Duration(seconds: 1),
];

/// Deletes the database [fileName] and everything beside it.
///
/// Throws [DatabaseInUseElsewhere], with nothing deleted, while this app or another running copy has it open.
Future<void> deleteSlimmDatabase({
  required String fileName,
  String? directoryPath,
}) =>
    whileUnheld(fileName, () async {
      final directory =
          directoryPath ?? (await getApplicationSupportDirectory()).path;
      final file = File(p.join(directory, fileName));
      if (!await file.parent.exists()) return;
      final marker = openMarkerOf(file);
      final claim = await marker.open(mode: FileMode.append);
      try {
        try {
          await claim.lock(FileLock.exclusive);
        } on FileSystemException catch (error) {
          throw DatabaseInUseElsewhere(error.message);
        }
        await _deleteAll(file);
      } finally {
        await claim.close();
      }
      await marker.delete();
    });

Future<void> _deleteAll(File file) async {
  for (final wait in _deleteRetries) {
    await Future<void>.delayed(wait);
    try {
      for (final suffix in _besideDatabase) {
        final beside = File('${file.path}$suffix');
        if (await beside.exists()) await beside.delete();
      }
      return;
    } on FileSystemException {
      if (wait == _deleteRetries.last) rethrow;
    }
  }
}

/// A copy from before the open marker existed may have a file it has not listed yet, but not for this long.
const _untouchedFor = Duration(days: 1);

/// The generated databases on disk that nothing wrote to lately, for a sweep to compare with the account list.
Future<List<String>> generatedDatabaseFiles({String? directoryPath}) async {
  final directory = Directory(
    directoryPath ?? (await getApplicationSupportDirectory()).path,
  );
  if (!await directory.exists()) return const [];
  final before = DateTime.now().subtract(_untouchedFor);
  final found = <String>[];
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! File) continue;
    final name = p.basename(entry.path);
    if (!isGeneratedDatabaseFile(name)) continue;
    if ((await entry.lastModified()).isBefore(before)) found.add(name);
  }
  return found;
}

/// Never needed: opening already sets a damaged file aside, see `open_recovery.dart`.
Future<void> clearSlimmDatabase({String? fileName}) {
  throw UnsupportedError('only a browser database is cleared by the app');
}
