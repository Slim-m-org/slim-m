// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Carries what only this device holds from a damaged database into the fresh
/// one that replaces it; everything else downloads again from the server.
library;

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../database.dart';

class UnsentCarryOver {
  UnsentCarryOver._(this._rows, {required this.complete});

  /// When the database never opened far enough to be read.
  UnsentCarryOver.nothing() : this._(const [], complete: false);

  final List<(TableInfo<Table, Object?>, List<Insertable<Object?>>)> _rows;

  /// Whether every draft and unsent message could be read.
  final bool complete;

  static Future<UnsentCarryOver> read(SlimmDatabase db) async {
    final rows = <(TableInfo<Table, Object?>, List<Insertable<Object?>>)>[];
    var complete = true;
    Future<void> keep<T extends Table, D extends Insertable<D>>(
      TableInfo<T, D> table, [
      Expression<bool> Function(T)? where,
    ]) async {
      try {
        final query = db.select(table);
        if (where != null) query.where(where);
        rows.add((table, await query.get()));
      } on Object catch (error, stack) {
        complete = false;
        AppLog.warning(
          LogTag.data,
          'a damaged table could not be carried over',
          error: error,
          stack: stack,
          context: {'table': table.actualTableName},
        );
      }
    }

    await keep(db.channelDrafts);
    await keep(db.messages, (m) => m.pending | m.failed);
    await keep(db.pendingAttachments);
    await keep(db.canvasPersonalLayouts);
    await keep(db.storeOwners);
    return UnsentCarryOver._(rows, complete: complete);
  }

  Future<void> writeTo(SlimmDatabase db) => db.batch((batch) {
        for (final (table, rows) in _rows) {
          batch.insertAll(table, rows, mode: InsertMode.insertOrIgnore);
        }
      });
}
