// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which databases this process has open, so none is deleted under a reader.
library;

import 'dart:async';

import 'database_file_claim.dart';
import 'database_key.dart' show DatabaseInUseElsewhere;

/// Lets go of what [holdDatabase] took; safe to call twice.
typedef ReleaseHold = Future<void> Function();

/// Says to other running copies that this one has the file open.
typedef ClaimFile = Future<ReleaseHold> Function(String fileName);

class DatabaseHold {
  DatabaseHold._(this.ready, this.release);

  /// Completes when the file may be opened; never fails.
  final Future<void> ready;
  final ReleaseHold release;
}

class _Held {
  _Held(this.claim);

  int holders = 0;
  final Future<ReleaseHold> claim;
  final closed = Completer<void>();
}

final _held = <String, _Held>{};
final _clearing = <String, Future<void>>{};

/// Counts [fileName] as open here, from before it is opened until it has closed.
///
/// One claim is shared by every holder in the process: closing a second one would drop the first one's lock.
DatabaseHold holdDatabase(
  String fileName, {
  ClaimFile claim = claimDatabaseFile,
}) {
  // Shared by the whole process, so it must not run on the clock of a widget test that happened to ask first.
  final held = _held[fileName] ??= _Held(
    Zone.root.run(() => _claimAfterClearing(fileName, claim)),
  );
  held.holders++;
  var released = false;
  return DatabaseHold._(held.claim.then((_) {}), () async {
    if (released) return;
    released = true;
    if (--held.holders > 0) return;
    if (identical(_held[fileName], held)) _held.remove(fileName);
    await (await held.claim)();
    held.closed.complete();
  });
}

Future<ReleaseHold> _claimAfterClearing(
    String fileName, ClaimFile claim) async {
  await _clearing[fileName];
  return claim(fileName);
}

/// Completes once nothing in this process has [fileName] open.
Future<void> databaseReleased(String fileName) async {
  for (var held = _held[fileName]; held != null; held = _held[fileName]) {
    await held.closed.future;
  }
}

/// Runs [body] while nothing in this process has [fileName] open, or throws [DatabaseInUseElsewhere].
Future<void> whileUnheld(String fileName, Future<void> Function() body) async {
  if (_held.containsKey(fileName) || _clearing.containsKey(fileName)) {
    throw const DatabaseInUseElsewhere('open in this app');
  }
  final done = Completer<void>();
  _clearing[fileName] = done.future;
  try {
    await body();
  } finally {
    unawaited(_clearing.remove(fileName));
    done.complete();
  }
}
