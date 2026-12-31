// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The stored copy of the saved-messages list.
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' as api;

import 'database.dart';
import 'message_store.dart';
import 'message_store_owner.dart';

extension MessageStoreSaved on MessageStore {
  /// Makes [entries], each the server's JSON for one saved message, the whole stored list.
  ///
  /// Deletes and edits seen while the answer was under way hold over it. Nothing
  /// is written when the store is not [owner]'s; see [MessageStore.saveDraft].
  Future<void> replaceSavedCopies(
    List<Map<String, dynamic>> entries, {
    String? owner,
  }) =>
      db.transaction(() async {
        if (owner != null && !await isStoreOf(this, owner)) return;
        await db.delete(db.savedCopies).go();
        await db.batch((batch) {
          batch.insertAll(
            db.savedCopies,
            [
              for (final entry in entries)
                if (!recentOps.isRemoved(entry['id'] as String))
                  _row(_withSeenEdit(entry)),
            ],
            mode: InsertMode.insertOrReplace,
          );
        });
      });

  /// The stored entries, newest save first, or none when the store is not [owner]'s.
  Future<List<Map<String, dynamic>>> savedCopies({String? owner}) =>
      db.transaction(() async {
        if (owner != null && !await isStoreOf(this, owner)) return const [];
        final rows = await (db.select(db.savedCopies)
              ..orderBy([(row) => OrderingTerm.desc(row.savedAt)]))
            .get();
        return [
          for (final row in rows) jsonDecode(row.body) as Map<String, dynamic>,
        ];
      });

  Future<void> dropSavedCopy(String messageId) => (db.delete(db.savedCopies)
        ..where((row) => row.messageId.equals(messageId)))
      .go();

  Map<String, dynamic> _withSeenEdit(Map<String, dynamic> entry) {
    final edit = recentOps.newerThan(
      entry['id'] as String,
      entry['edited_at'] as int?,
    );
    return edit == null
        ? entry
        : _edited(entry, edit.content, edit.editedAt, edit.mentions);
  }
}

SavedCopiesCompanion _row(Map<String, dynamic> entry) =>
    SavedCopiesCompanion.insert(
      messageId: entry['id'] as String,
      channelId: entry['channel_id'] as String,
      savedAt: entry['saved_at'] as int,
      body: jsonEncode(entry),
    );

Map<String, dynamic> _edited(
  Map<String, dynamic> entry,
  String content,
  int? editedAt,
  List<api.CopiedMention> mentions,
) =>
    {
      ...entry,
      'content': content,
      'edited_at': editedAt,
      'copied_mentions': [for (final mention in mentions) mention.toJson()],
    };

/// Carries an edit of [messageId] into its saved copy, unless the copy's own is newer.
Future<void> editSavedCopy(
  SlimmDatabase db,
  String messageId,
  String content,
  int? editedAt,
  List<api.CopiedMention> mentions,
) =>
    _rewrite(
      db,
      messageId,
      (entry) => (entry['edited_at'] as int? ?? 0) > (editedAt ?? 0)
          ? entry
          : _edited(entry, content, editedAt, mentions),
    );

/// Drops what the saved copy of a forward quotes, once its original was removed.
Future<void> removeSavedForward(SlimmDatabase db, String messageId) =>
    _rewrite(db, messageId, (entry) {
      final forwarded = entry['forwarded'];
      if (forwarded is! Map<String, dynamic>) return entry;
      return {
        ...entry,
        'forwarded': {
          for (final key in ['channel_id', 'message_id', 'created_at'])
            key: forwarded[key],
          'content': '',
          'removed': true,
        },
      };
    });

Future<void> _rewrite(
  SlimmDatabase db,
  String messageId,
  Map<String, dynamic> Function(Map<String, dynamic> entry) change,
) =>
    db.transaction(() async {
      final held = await (db.select(db.savedCopies)
            ..where((row) => row.messageId.equals(messageId)))
          .getSingleOrNull();
      if (held == null) return;
      final entry = jsonDecode(held.body) as Map<String, dynamic>;
      await db.update(db.savedCopies).replace(_row(change(entry)));
    });

/// Drops every saved copy from a channel no longer held, after one was taken away.
///
/// A thread this device never opened has no row that would say it went with its
/// channel, so its copies go too; the server's next answer brings back what is still allowed.
Future<void> dropUnheldSavedCopies(SlimmDatabase db) =>
    (db.delete(db.savedCopies)
          ..where((row) => row.channelId.isNotInQuery(
              db.selectOnly(db.channels)..addColumns([db.channels.id]))))
        .go();
