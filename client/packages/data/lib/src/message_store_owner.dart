// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose rows the local store holds, checked before a signed-in person sees any of them.
library;

import 'package:drift/drift.dart';

import 'connection/unsent_carry_over.dart';
import 'database.dart';
import 'message_store.dart';

/// Makes [store] the store of [userId], clearing it first when it is somebody else's.
///
/// Returns the ids of the channels that were cleared, or null when the store was kept.
/// A store with no owner recorded is only somebody else's when its unsent messages are and none in it is [userId]'s own,
/// or when [firstUser], who was signed in when it was opened, is somebody else.
Future<List<String>?> settleStoreOwner(
  MessageStore store,
  String userId, {
  String? firstUser,
}) =>
    store.db.transaction(() async {
      final db = store.db;
      final owner = await db.select(db.storeOwners).getSingleOrNull();
      if (owner?.userId == userId) return null;
      final foreign = owner != null ||
          firstUser != null && firstUser != userId ||
          (await _unsentOfOthers(store, userId)).isNotEmpty &&
              !await hasMessageFrom(store, userId);
      List<String>? cleared;
      if (foreign) {
        cleared = [for (final c in await store.allChannels()) c.id];
        await store.clear();
      } else {
        await _dropUnsentOfOthers(store, userId);
      }
      await _recordOwner(db, userId);
      return cleared;
    });

Future<void> _recordOwner(SlimmDatabase db, String userId) =>
    db.into(db.storeOwners).insertOnConflictUpdate(
          StoreOwnersCompanion.insert(slot: const Value(0), userId: userId),
        );

/// Whether the store may be read and written for [userId]: it is theirs, or nobody's is recorded.
Future<bool> isStoreOf(MessageStore store, String userId) async {
  final owner = await store.db.select(store.db.storeOwners).getSingleOrNull();
  return owner == null || owner.userId == userId;
}

/// Clears [store] after [userId] left it, unless it has since become somebody else's.
///
/// With [keepUnsent] what only this device has, drafts and unsent messages, waits there for [userId];
/// [settleStoreOwner] still removes it when somebody else signs in instead.
///
/// Returns the ids of the channels that were cleared, or null when the store was kept.
Future<List<String>?> clearStoreOf(
  MessageStore store,
  String userId, {
  bool keepUnsent = false,
}) =>
    store.db.transaction(() async {
      if (!await isStoreOf(store, userId)) return null;
      final cleared = [for (final c in await store.allChannels()) c.id];
      final unsent = keepUnsent ? await UnsentCarryOver.read(store.db) : null;
      await store.clear();
      if (unsent != null) {
        await unsent.writeTo(store.db);
        // A store from before owners were recorded would hand them to whoever comes next.
        await _recordOwner(store.db, userId);
      }
      return cleared;
    });

Future<List<String>> _unsentOfOthers(MessageStore store, String userId) async {
  final messages = store.db.messages;
  final query = store.db.selectOnly(messages)
    ..addColumns([messages.id])
    ..where(messages.pending.equals(true) | messages.failed.equals(true))
    ..where(messages.authorId.equals(userId).not());
  return [for (final row in await query.get()) row.read(messages.id)!];
}

/// An unsent message was typed on this device, so one by another author is never this person's.
Future<void> _dropUnsentOfOthers(MessageStore store, String userId) async {
  final db = store.db;
  final ids = await _unsentOfOthers(store, userId);
  if (ids.isEmpty) return;
  await (db.delete(db.messages)..where((m) => m.id.isIn(ids))).go();
  await (db.delete(db.pendingAttachments)..where((a) => a.messageId.isIn(ids)))
      .go();
}
