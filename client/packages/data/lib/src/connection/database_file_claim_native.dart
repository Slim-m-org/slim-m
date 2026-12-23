// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'encrypted_database.dart' show runsBesideOtherCopies;

/// The empty file beside [database] that every copy with it open keeps locked.
///
/// SQLite's own lock is only held during a write, so it says nothing about a copy that is idle.
File openMarkerOf(File database) => File('${database.path}.open');

/// Holds the marker of [fileName] until the returned function is called.
///
/// Best effort: without it the file still opens, and only the sweep for left over files goes without knowing.
Future<Future<void> Function()> claimDatabaseFile(
  String fileName, {
  String? directoryPath,
}) async {
  if (!runsBesideOtherCopies) return () async {};
  RandomAccessFile? marker;
  try {
    final directory =
        directoryPath ?? (await getApplicationSupportDirectory()).path;
    await Directory(directory).create(recursive: true);
    marker = await openMarkerOf(File(p.join(directory, fileName)))
        .open(mode: FileMode.append);
    await marker.lock(FileLock.blockingShared);
    return marker.close;
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Could not mark the local database as open',
      error,
      stack,
    );
    await marker?.close();
    return () async {};
  }
}
