// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:drift/drift.dart' show QueryExecutor;
// ignore: experimental_member_use, the stable drift/isolate.dart does not compile for the web
import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../database.dart';

/// How long the browser database waits before each further try to open.
///
/// The worker downloads `sqlite3.wasm` on the first query, so one lost request
/// used to leave the app without channels until somebody pressed Retry.
const browserOpenRetries = [
  Duration(milliseconds: 300),
  Duration(seconds: 1),
  Duration(seconds: 3),
];

/// Opens the database, and with [retryAfter] returns it only once a query answers.
///
/// Each failed copy is closed before the next try: the worker keeps answering
/// with the first failure for as long as a client stays connected to it.
Future<SlimmDatabase> openAnsweringDatabase(
  Future<QueryExecutor> Function() open, {
  List<Duration> retryAfter = const [],
}) async {
  for (final wait in retryAfter) {
    try {
      return await _openAndAsk(open);
    } catch (error, stack) {
      AppLog.warning(
        LogTag.data,
        'the local database did not answer, trying again',
        error: error,
        stack: stack,
      );
      await Future<void>.delayed(wait);
    }
  }
  return retryAfter.isEmpty ? SlimmDatabase(await open()) : _openAndAsk(open);
}

Future<SlimmDatabase> _openAndAsk(Future<QueryExecutor> Function() open) async {
  final db = SlimmDatabase(await open());
  try {
    await db.customSelect('SELECT 1').get();
    return db;
  } catch (_) {
    await db.close().catchError(
          (Object error) =>
              AppLog.swallowed(LogTag.data, 'close a dead database', error),
        );
    rethrow;
  }
}

/// A short name for [error] that a screenshot can carry.
///
/// A worker or isolate wraps the real failure in a [DriftRemoteException],
/// whose own type says nothing and is minified in a release web build.
String databaseFailureName(Object error) {
  if (error is! DriftRemoteException) return '${error.runtimeType}';
  final cause = '${error.remoteCause}'.split('\n').first.trim();
  return cause.length <= _causeLimit
      ? cause
      : '${cause.substring(0, _causeLimit)}...';
}

const _causeLimit = 90;
