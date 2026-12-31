// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The stored copy of the saved-messages list.
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import 'database.dart';
import 'message_store.dart';

extension MessageStoreSaved on MessageStore {
  /// Makes [entries], each the server's JSON for one saved message, the whole stored list.
  Future<void> replaceSavedCopies(List<Map<String, dynamic>> entries) =>
      db.transaction(() async {
        await db.delete(db.savedCopies).go();
        await db.batch((batch) {
          batch.insertAll(
            db.savedCopies,
            [
              for (final entry in entries)
                SavedCopiesCompanion.insert(
                  messageId: entry['id'] as String,
                  channelId: entry['channel_id'] as String,
                  savedAt: entry['saved_at'] as int,
                  body: jsonEncode(entry),
                ),
            ],
            mode: InsertMode.insertOrReplace,
          );
        });
      });

  /// The stored entries, newest save first.
  Future<List<Map<String, dynamic>>> savedCopies() async {
    final rows = await (db.select(db.savedCopies)
          ..orderBy([(row) => OrderingTerm.desc(row.savedAt)]))
        .get();
    return [
      for (final row in rows) jsonDecode(row.body) as Map<String, dynamic>,
    ];
  }

  Future<void> dropSavedCopy(String messageId) => (db.delete(db.savedCopies)
        ..where((row) => row.messageId.equals(messageId)))
      .go();
}
