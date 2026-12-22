// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser's side of [DatabaseClaims].
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web/web.dart' as web;

import '../database.dart';
import 'database_claim.dart';
import 'web_assets.dart';

/// The claims on [database], or null where the browser has no Web Locks, as on
/// a page served without https. [ownWorker] is for a tab that got no shared one.
DatabaseClaims? browserDatabaseClaims(
  String database, {
  bool ownWorker = false,
}) {
  final locks = _browserLocks;
  if (locks == null) return null;
  return DatabaseClaims(
    _WebLocks(locks),
    database,
    version: '$driftWorkerDigest.$slimmSchemaVersion',
    shareable: !ownWorker && globalContext.has('SharedWorker'),
  );
}

web.LockManager? get _browserLocks {
  try {
    return web.window.navigator.getProperty<web.LockManager?>('locks'.toJS);
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Web Locks are unavailable; the database opens unclaimed',
      error,
      stack,
    );
    return null;
  }
}

class _WebLocks implements DatabaseLocks {
  _WebLocks(this._locks);

  final web.LockManager _locks;

  @override
  Future<List<HeldLock>> held() async {
    final snapshot = await _locks.query().toDart;
    return [
      for (final lock in snapshot.held.toDart)
        (name: lock.name, tab: lock.clientId),
    ];
  }

  @override
  Future<ReleaseClaim> hold(String name) async {
    final granted = Completer<void>();
    final done = Completer<JSAny?>();
    JSPromise<JSAny?> onGranted(JSAny? _) {
      granted.complete();
      return done.future.toJS;
    }

    final released = _locks
        .request(name, web.LockOptions(mode: 'shared'), onGranted.toJS)
        .toDart
        .then<void>((_) {}, onError: granted.completeError);
    await granted.future;
    return () {
      if (!done.isCompleted) done.complete(null);
      return released;
    };
  }

  @override
  Future<T> exclusive<T>(String name, Future<T> Function() body) async {
    final result = Completer<T>();
    JSPromise<JSAny?> onGranted(JSAny? _) {
      final run = Future.sync(body);
      result.complete(run);
      return run.then<JSAny?>((_) => null, onError: (_) => null).toJS;
    }

    unawaited(
      _locks.request(name, onGranted.toJS).toDart.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (!result.isCompleted) result.completeError(error, stack);
        },
      ),
    );
    return result.future;
  }
}
