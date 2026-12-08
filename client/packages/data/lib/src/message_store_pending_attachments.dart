// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' as api;
import 'database.dart';
import 'message_store.dart';

/// Marks a stored id as a spoiler. Attachment ids are hex, so the mark can
/// never collide with one, and rows written before spoilers read as plain.
const spoilerMark = '!';

/// Remembers the ids a queued send carries, or forgets them when it has none.
Future<void> savePendingAttachments(
  MessageStore store,
  String messageId,
  List<String> ids,
  List<String> spoilerIds, {
  bool mentionReply = true,
  List<api.Attachment> info = const [],
}) async {
  final infoJson = info.isEmpty ? null : _encodeInfo(info, spoilerIds);
  ids = [
    for (final id in ids) spoilerIds.contains(id) ? '$spoilerMark$id' : id,
  ];
  if (ids.isEmpty && mentionReply) {
    await forgetPendingAttachments(store, messageId);
    return;
  }
  await store.db.into(store.db.pendingAttachments).insertOnConflictUpdate(
        PendingAttachmentsCompanion.insert(
          messageId: messageId,
          attachmentIds: ids,
          mentionReply: Value(mentionReply ? null : false),
          attachmentInfo: Value(infoJson),
        ),
      );
}

Future<List<String>> pendingAttachmentIds(
  MessageStore store,
  String messageId, {
  bool spoilersOnly = false,
}) async {
  final row = await (store.db.select(store.db.pendingAttachments)
        ..where((p) => p.messageId.equals(messageId)))
      .getSingleOrNull();
  if (row == null) return const [];
  return [
    for (final id in row.attachmentIds)
      if (!spoilersOnly || id.startsWith(spoilerMark))
        id.startsWith(spoilerMark) ? id.substring(1) : id,
  ];
}

Future<bool> pendingMentionReply(MessageStore store, String messageId) async {
  final row = await (store.db.select(store.db.pendingAttachments)
        ..where((p) => p.messageId.equals(messageId)))
      .getSingleOrNull();
  return row?.mentionReply ?? true;
}

Future<void> forgetPendingAttachments(
  MessageStore store,
  String messageId,
) async {
  await (store.db.delete(store.db.pendingAttachments)
        ..where((p) => p.messageId.equals(messageId)))
      .go();
}

String _encodeInfo(List<api.Attachment> info, List<String> spoilerIds) =>
    jsonEncode([
      for (final a in info)
        {
          'id': a.id,
          'filename': a.filename,
          'content_type': a.contentType,
          'size': a.size,
          'spoiler': a.spoiler || spoilerIds.contains(a.id),
        },
    ]);

/// The files a queued send carries, as far as they were recorded, for Edit to
/// put back in the composer; empty for a row written before they were kept.
Future<List<api.Attachment>> pendingAttachmentInfo(
  MessageStore store,
  String messageId,
) async {
  final row = await (store.db.select(store.db.pendingAttachments)
        ..where((p) => p.messageId.equals(messageId)))
      .getSingleOrNull();
  final raw = row?.attachmentInfo;
  if (raw == null) return const [];
  return [
    for (final entry in jsonDecode(raw) as List)
      api.Attachment(
        id: (entry as Map)['id'] as String,
        filename: entry['filename'] as String,
        contentType: entry['content_type'] as String,
        size: entry['size'] as int,
        spoiler: entry['spoiler'] as bool? ?? false,
      ),
  ];
}
