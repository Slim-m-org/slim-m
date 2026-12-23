// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser backend: sqlite3 compiled to WebAssembly, hosted in a worker
/// so the query loop never blocks the frame.
///
/// Both asset names are fixed by what `web/` serves; see `web/README.md` in
/// the app package for where those two files come from and how to refresh
/// them. They are served from the app's own origin, never a CDN, so a
/// self-hosted deployment stays self-contained.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web/web.dart' as web;

import 'account_database_files.dart';
import 'database_claim.dart';
import 'database_claim_web.dart';
import 'database_hold.dart';
import 'database_key.dart';
import 'web_assets.dart';

/// The IndexedDB/OPFS database name. Changing it orphans every existing
/// browser's cache rather than migrating it.
const slimmDatabaseName = 'slimm';

/// The browser database for [fileName]: the legacy name for the default file,
/// the file's own name without its extension for any other.
String webDatabaseName(String? fileName) {
  if (fileName == null || fileName == 'slimm.sqlite') return slimmDatabaseName;
  return fileName.endsWith('.sqlite')
      ? fileName.substring(0, fileName.length - '.sqlite'.length)
      : fileName;
}

/// Opens the browser-backed database, letting drift pick the most durable
/// storage the browser offers: OPFS first, then IndexedDB, then memory.
///
/// The cache is disposable by design (see `SlimmDatabase`'s migration notes),
/// so an unlucky browser degrades to re-syncing rather than to losing
/// anything the server does not already hold.
///
/// Not encrypted, and [keys] goes unused: a browser has no place to keep a key
/// that script on the same origin cannot also read, so encrypting here would
/// be theatre. See docs/decisions/0042-encrypt-local-database.md.
///
/// Throws [DatabaseInUseByOtherTab] before it touches the storage when another
/// tab has the database open in a way this one cannot share. [onReset] goes
/// unused too: nothing is read here, so damage shows at the first query and
/// `openAnsweringDatabase` clears it.
///
/// Throws too when a file it needs did not download or a worker did not start, unless this is the [lastTry]: drift
/// would quietly give this tab a worker of its own beside the shared one, or
/// keep nothing at all. On the last try such a tab has the database alone.
Future<QueryExecutor> openSlimmDatabase({
  required DatabaseKeyStore keys,
  String? directoryPath,
  String? fileName,
  void Function(DatabaseResetReason reason)? onReset,
  bool lastTry = true,
}) async {
  final name = webDatabaseName(fileName);
  await cacheDatabaseFiles(_download, lastTry: lastTry);
  var release = await _claim(name);
  final WasmDatabaseResult result;
  QueryExecutor? opened;
  try {
    result = await WasmDatabase.open(
      databaseName: name,
      sqlite3Uri: sqliteWasmUri,
      driftWorkerUri: driftWorkerUri,
    );
    opened = result.resolvedExecutor;
    if (!lastTry && _lostItsWorker(result)) {
      throw StateError('a database worker did not start');
    }
    if (result.chosenImplementation ==
        WasmStorageImplementation.unsafeIndexedDb) {
      // Nothing is read before the first query, so the claims can still be swapped.
      await release();
      release = await _claim(name, ownWorker: true);
    }
  } catch (_) {
    try {
      await opened?.close();
    } finally {
      await release();
    }
    rethrow;
  }
  if (result.chosenImplementation == WasmStorageImplementation.inMemory) {
    // Said out loud because the symptom otherwise reads as a sync bug: every
    // reload starts from an empty channel list and refetches everything.
    AppLog.warning(
      LogTag.data,
      'no durable storage in this browser; the local cache is memory-only',
      context: {'missing': result.missingFeatures.join(', ')},
    );
  }
  final connection = result.resolvedExecutor;
  return connection.interceptWith(
    _ReleaseWhenClosed(connection.executor, release),
  );
}

Future<void> _download(Uri file) async {
  final answer = await web.window.fetch('$file'.toJS).toDart;
  if (!answer.ok) throw StateError('$file answered ${answer.status}');
  // Only a body read to its end is sure to be in the cache.
  await answer.arrayBuffer().toDart;
}

/// Whether drift fell back to storage no other tab can share only because a
/// worker's download or start failed.
bool _lostItsWorker(WasmDatabaseResult result) =>
    result.missingFeatures.contains(MissingBrowserFeature.workerError) &&
    const {
      WasmStorageImplementation.unsafeIndexedDb,
      WasmStorageImplementation.inMemory,
    }.contains(result.chosenImplementation);

Future<ReleaseClaim> _claim(String name, {bool ownWorker = false}) async {
  try {
    final claims = browserDatabaseClaims(name, ownWorker: ownWorker);
    if (claims != null) return await claims.claim();
  } on DatabaseInUseByOtherTab {
    rethrow;
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Web Locks failed; the database opens unclaimed',
      error,
      stack,
    );
  }
  return () async {};
}

class _ReleaseWhenClosed extends QueryInterceptor {
  _ReleaseWhenClosed(this._root, this._release);

  final QueryExecutor _root;
  final ReleaseClaim _release;

  /// Also called for the exclusive executors opened within the root one.
  @override
  Future<void> close(QueryExecutor inner) async {
    await inner.close();
    if (identical(inner, _root)) await _release();
  }
}

/// The worker closes its copy a moment after the last tab let go of it.
const _clearRetries = [
  Duration(milliseconds: 100),
  Duration(milliseconds: 500),
  Duration(seconds: 2),
];

/// Deletes the browser database for [fileName], for one found damaged.
///
/// Throws [DatabaseInUseByOtherTab], with nothing deleted, while any tab still
/// has it open.
Future<void> clearSlimmDatabase({String? fileName}) async {
  final name = webDatabaseName(fileName);
  final claims = browserDatabaseClaims(name);
  await (claims == null
      ? _delete(name)
      : claims.whileUnclaimed(() => _delete(name)));
}

/// Deletes the browser database for [fileName] of an account that is gone.
///
/// Throws, with nothing deleted, while any tab has it open, and also where the
/// browser has no Web Locks and so cannot say whether one does.
Future<void> deleteSlimmDatabase({
  required String fileName,
  String? directoryPath,
}) =>
    whileUnheld(fileName, () async {
      final name = webDatabaseName(fileName);
      final claims = browserDatabaseClaims(name);
      if (claims == null) {
        throw const DatabaseInUseByOtherTab('no Web Locks to ask with');
      }
      await claims.whileUnclaimed(() => _delete(name));
    });

/// The generated databases this browser holds, as the file names the account list uses.
Future<List<String>> generatedDatabaseFiles({String? directoryPath}) async => [
      for (final name in {...await _indexedDbNames(), ...await _opfsNames()})
        if (isGeneratedDatabaseFile('$name.sqlite')) '$name.sqlite',
    ];

/// Empty in a browser too old to list them, which leaves such a file where it is.
Future<List<String>> _indexedDbNames() async {
  final factory = web.window.indexedDB;
  if (!factory.has('databases')) return const [];
  final stored = await factory.databases().toDart;
  return [for (final entry in stored.toDart) entry.name];
}

/// Where drift keeps one directory per database.
const _driftDirectory = 'drift_db';

Future<List<String>> _opfsNames() async {
  final names = <String>[];
  try {
    final root = await web.window.navigator.storage.getDirectory().toDart;
    final drift = await root.getDirectoryHandle(_driftDirectory).toDart;
    final keys = drift.callMethod<JSObject>('keys'.toJS);
    while (true) {
      final step =
          await keys.callMethod<JSPromise<JSObject>>('next'.toJS).toDart;
      if (step.getProperty<JSBoolean>('done'.toJS).toDart) break;
      names.add(step.getProperty<JSString>('value'.toJS).toDart);
    }
  } on Object catch (error) {
    // The directory is missing in every browser that never used this storage.
    AppLog.debug(LogTag.data, 'no databases in private storage: $error');
  }
  return names;
}

Future<void> _delete(String name) async {
  for (final wait in _clearRetries) {
    await Future<void>.delayed(wait);
    final (probed, stored) = await _stored(name);
    for (final database in stored) {
      await _deleteOne(probed, database);
    }
    // Asked again, as drift reports a refused OPFS delete as a success.
    if ((await _stored(name)).$2.isEmpty) return;
  }
  throw const DatabaseInUseByOtherTab('the browser would not delete it');
}

Future<void> _deleteOne(
    WasmProbeResult probed, ExistingDatabase database) async {
  try {
    await probed.deleteDatabase(database);
  } on Object catch (error, stack) {
    AppLog.warning(
      LogTag.data,
      'the damaged database is still open somewhere',
      error: error,
      stack: stack,
    );
  }
}

Future<(WasmProbeResult, List<ExistingDatabase>)> _stored(String name) async {
  final probed = await WasmDatabase.probe(
    sqlite3Uri: sqliteWasmUri,
    driftWorkerUri: driftWorkerUri,
    databaseName: name,
  );
  return (
    probed,
    probed.existingDatabases.where((d) => d.$2 == name).toSet().toList(),
  );
}
