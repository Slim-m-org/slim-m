// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The URLs of the two files the browser database is made of.
///
/// Keyed on each file's own sha256 and never on the app's build: a browser
/// runs one shared worker per URL, so tabs of two builds would otherwise get
/// a worker each on one database and overwrite each other's pages.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag, versionedWebAssetUrl;

/// The start of `DRIFT_SHA` in the app's `tool/fetch_web_assets.sh`.
const driftWorkerDigest = '191fc9db018d';

/// The start of `SQLITE3_SHA` in the same script.
const sqliteWasmDigest = '13d3f11d05b3';

final driftWorkerUri = Uri.parse(
  versionedWebAssetUrl('drift_worker.js', build: driftWorkerDigest),
);

final sqliteWasmUri = Uri.parse(
  versionedWebAssetUrl('sqlite3.wasm', build: sqliteWasmDigest),
);

/// Puts both files in the browser's cache through [download] before any worker asks for them.
///
/// A tab reloaded while the shared worker waits for a file cannot let go of that worker,
/// which then answers later tabs with the failure. A failure throws, for the caller to
/// open again, except on the [lastTry]: the browser may still hold a copy for the worker.
Future<void> cacheDatabaseFiles(
  Future<void> Function(Uri file) download, {
  required bool lastTry,
}) async {
  try {
    await Future.wait([driftWorkerUri, sqliteWasmUri].map(download));
  } on Object catch (error, stack) {
    if (!lastTry) rethrow;
    AppLog.swallowed(
      LogTag.data,
      'The database files did not download; opening with what the browser has',
      error,
      stack,
    );
  }
}
