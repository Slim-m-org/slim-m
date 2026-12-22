// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:drift/drift.dart' show QueryExecutor;
// ignore: experimental_member_use, the stable drift/isolate.dart does not compile for the web
import 'package:drift/remote.dart' show DriftRemoteException;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../database.dart';
import 'database_damage.dart';
import 'database_key.dart' show DatabaseResetReason;
import 'unsent_carry_over.dart';

/// How long the browser database waits before each further try to open.
///
/// The worker downloads `sqlite3.wasm` on the first query, so one lost request
/// used to leave the app without channels until somebody pressed Retry.
const browserOpenRetries = [
  Duration(milliseconds: 300),
  Duration(seconds: 1),
  Duration(seconds: 3),
];

/// Past this only the last try is left, so a slow failure is not sat through four times.
const _retryWithin = Duration(seconds: 10);

/// Opens the database once. [lastTry] tells it that no retry follows, so it has
/// to make do with what it gets.
typedef OpenExecutor = Future<QueryExecutor> Function({required bool lastTry});

/// Opens the database, and with [retryAfter] returns it only once it answers.
///
/// Each failed copy is closed before the next try: the worker keeps answering
/// with the first failure for as long as a client stays connected to it.
///
/// A damaged file is not retried. [clearDamaged] deletes it once, drafts and
/// unsent messages are carried into the fresh one, and [onReset] says whether
/// that worked.
Future<SlimmDatabase> openAnsweringDatabase(
  OpenExecutor open, {
  List<Duration> retryAfter = const [],
  Future<void> Function()? clearDamaged,
  void Function(DatabaseResetReason reason)? onReset,
  Duration retryWithin = _retryWithin,
}) async {
  if (retryAfter.isEmpty) return SlimmDatabase(await open(lastTry: true));
  try {
    return await _openRetrying(open, retryAfter, retryWithin);
  } on _Damaged catch (damaged, stack) {
    if (clearDamaged == null) Error.throwWithStackTrace(damaged.cause, stack);
    AppLog.warning(
      LogTag.data,
      'the local database is damaged; a fresh one starts',
      error: damaged.cause,
      stack: stack,
    );
    await clearDamaged();
    return _startFresh(
      open,
      retryAfter,
      retryWithin,
      damaged.unsent,
      onReset,
    );
  }
}

/// A failed open of a file that is damaged, with what could be read from it.
class _Damaged implements Exception {
  const _Damaged(this.cause, this.unsent);

  final Object cause;
  final UnsentCarryOver unsent;
}

Future<SlimmDatabase> _openRetrying(
  OpenExecutor open,
  List<Duration> retryAfter,
  Duration retryWithin,
) async {
  final spent = Stopwatch()..start();
  for (final wait in retryAfter) {
    try {
      return await _openAndAsk(open, lastTry: false);
    } on _Damaged {
      rethrow;
    } catch (error, stack) {
      AppLog.warning(
        LogTag.data,
        'the local database did not answer, trying again',
        error: error,
        stack: stack,
      );
      if (spent.elapsed >= retryWithin) break;
      await Future<void>.delayed(wait);
    }
  }
  return _openAndAsk(open, lastTry: true);
}

Future<SlimmDatabase> _startFresh(
  OpenExecutor open,
  List<Duration> retryAfter,
  Duration retryWithin,
  UnsentCarryOver unsent,
  void Function(DatabaseResetReason reason)? onReset,
) async {
  var kept = unsent.complete;
  try {
    final db = await _openRetrying(open, retryAfter, retryWithin);
    await unsent.writeTo(db).catchError((Object error, StackTrace stack) {
      kept = false;
      AppLog.error(
        LogTag.data,
        'Drafts and unsent messages could not be carried over',
        error: error,
        stack: stack,
      );
    });
    return db;
  } on _Damaged catch (again, stack) {
    kept = false;
    Error.throwWithStackTrace(again.cause, stack);
  } catch (_) {
    kept = false;
    rethrow;
  } finally {
    // Also when the fresh one will not open: the old rows are gone either way.
    onReset?.call(
      kept
          ? DatabaseResetReason.damagedKeptUnsent
          : DatabaseResetReason.unreadable,
    );
  }
}

Future<SlimmDatabase> _openAndAsk(
  OpenExecutor open, {
  required bool lastTry,
}) async {
  final db = SlimmDatabase(await open(lastTry: lastTry));
  try {
    await db.customSelect('SELECT 1').get();
  } catch (error, stack) {
    await _close(db);
    if (!isDatabaseDamage(error)) rethrow;
    Error.throwWithStackTrace(
      _Damaged(error, UnsentCarryOver.nothing()),
      stack,
    );
  }
  try {
    await checkForDamage(db);
    return db;
  } catch (error, stack) {
    final damaged = isDatabaseDamage(error);
    final unsent = damaged ? await UnsentCarryOver.read(db) : null;
    await _close(db);
    if (unsent == null) rethrow;
    Error.throwWithStackTrace(_Damaged(error, unsent), stack);
  }
}

Future<void> _close(SlimmDatabase db) => db.close().catchError(
      (Object error) =>
          AppLog.swallowed(LogTag.data, 'close a dead database', error),
    );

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
