// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser database is only handed out once it answers, and a lost
/// download of SQLite is retried instead of reaching the user.
library;

import 'package:drift/drift.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

/// Stands in for the worker: it opens fine and fails on the first query.
class _DeadOpens {
  _DeadOpens(this.failures);

  int failures;
  int opened = 0;
  int closed = 0;
  final lastTries = <bool>[];

  Future<QueryExecutor> call({required bool lastTry}) async {
    opened++;
    lastTries.add(lastTry);
    final fail = failures-- > 0;
    return LazyDatabase(() async {
      if (fail) throw StateError('sqlite3.wasm did not load');
      return NativeDatabase.memory();
    }).interceptWith(_CountClose(() => closed++));
  }
}

class _CountClose extends QueryInterceptor {
  _CountClose(this.onClose);

  final void Function() onClose;

  @override
  Future<void> close(QueryExecutor inner) {
    onClose();
    return inner.close();
  }
}

const _noWait = [Duration.zero, Duration.zero, Duration.zero];

void main() {
  test('a first query that fails twice is retried on a fresh copy', () async {
    final opens = _DeadOpens(2);
    final db = await openAnsweringDatabase(opens.call, retryAfter: _noWait);
    addTearDown(db.close);

    expect((await db.customSelect('SELECT 7 AS n').getSingle()).data['n'], 7);
    expect(opens.opened, 3);
    expect(opens.closed, 2, reason: 'a dead copy left open keeps failing');
  });

  test('a database that never answers still reports its own error', () async {
    final opens = _DeadOpens(99);

    await expectLater(
      openAnsweringDatabase(opens.call, retryAfter: _noWait),
      throwsA(isA<StateError>()),
    );
    expect(opens.opened, _noWait.length + 1);
    expect(opens.closed, opens.opened);
    expect(
      opens.lastTries,
      [false, false, false, true],
      reason: 'only the last one may settle for a worker of its own',
    );
  });

  test('after a failure that took too long only the last try is made',
      () async {
    final opens = _DeadOpens(99);

    await expectLater(
      openAnsweringDatabase(
        opens.call,
        retryAfter: _noWait,
        retryWithin: Duration.zero,
      ),
      throwsA(isA<StateError>()),
    );
    expect(opens.opened, 2);
  });

  test('without retries the database is opened once and not queried', () async {
    final opens = _DeadOpens(1);
    final db = await openAnsweringDatabase(opens.call);
    addTearDown(() => db.close().onError<Object>((_, __) {}));

    expect(opens.opened, 1);
    expect(opens.lastTries, [true]);
  });

  test('the name shown is the cause, not the wrapper around it', () async {
    final worker = DriftIsolate.inCurrent(NativeDatabase.memory);
    final db = SlimmDatabase(await worker.connect());
    addTearDown(worker.shutdownAll);

    final error = await db
        .customSelect('SELECT id FROM nowhere')
        .get()
        .then<Object?>((_) => null, onError: (Object e) => e);

    expect(error, isA<DriftRemoteException>());
    expect(databaseFailureName(error!), contains('nowhere'));
    expect(databaseFailureName(StateError('x')), 'StateError');
  });
}
