// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a message carries beside its text, small enough to keep with its row.
///
/// Attachments, polls and calls live in memory only, for the open channels; a
/// list of conversations names them after a restart and offline from this.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' as api;

enum GistKind { photo, video, voice, file, files, poll, call, app, embed }

@immutable
class MessageGist {
  const MessageGist({
    this.kind,
    this.text,
    this.count = 1,
    this.callOutcome,
    this.callerId,
    this.repostOfAuthorId,
  });

  /// Null when only [repostOfAuthorId] is worth keeping.
  final GistKind? kind;

  /// A poll's question, an embed's title, or a file's name unless it is hidden.
  final String? text;

  /// How many files, for [GistKind.files].
  final int count;

  final api.CallOutcome? callOutcome;
  final String? callerId;

  /// The member a bot re-posted, so a list can hide one the reader blocked.
  final String? repostOfAuthorId;

  /// Null when [message] carries nothing, or is a live frame that leaves it out.
  static MessageGist? of(api.Message message) {
    final repostOf = message.repostOfAuthorId;
    if (message.call case final call?) {
      return MessageGist(
        kind: GistKind.call,
        callOutcome: call.outcome,
        callerId: call.callerId,
        repostOfAuthorId: repostOf,
      );
    }
    if (message.poll case final poll?) {
      return MessageGist(
        kind: GistKind.poll,
        text: poll.question,
        repostOfAuthorId: repostOf,
      );
    }
    final files = message.attachments;
    if (files.isNotEmpty) {
      final only = files.length == 1 ? files.single : null;
      return MessageGist(
        kind: only == null ? GistKind.files : _kindOf(only),
        text: only == null || only.spoiler ? null : only.filename,
        count: files.length,
        repostOfAuthorId: repostOf,
      );
    }
    if (message.appSurface != null) {
      return MessageGist(kind: GistKind.app, repostOfAuthorId: repostOf);
    }
    final embed = message.embeds.firstOrNull;
    if (embed != null) {
      return MessageGist(
        kind: GistKind.embed,
        text: embed.title ?? embed.description ?? embed.authorName,
        repostOfAuthorId: repostOf,
      );
    }
    return repostOf == null ? null : MessageGist(repostOfAuthorId: repostOf);
  }

  static GistKind _kindOf(api.Attachment file) => file.voice != null
      ? GistKind.voice
      : file.contentType.startsWith('image/')
          ? GistKind.photo
          : file.contentType.startsWith('video/')
              ? GistKind.video
              : GistKind.file;

  String encode() => jsonEncode({
        if (kind != null) 'kind': kind!.name,
        if (text != null) 'text': text,
        if (count != 1) 'count': count,
        if (callOutcome != null) 'outcome': callOutcome!.name,
        if (callerId != null) 'caller': callerId,
        if (repostOfAuthorId != null) 'repost_of': repostOfAuthorId,
      });

  /// Null for no text and for text this build cannot read.
  static MessageGist? decode(String? raw) {
    if (raw == null) return null;
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.data,
        'Could not read what a stored message carries',
        error,
        stack,
      );
      return null;
    }
    if (json is! Map<String, dynamic>) return null;
    return MessageGist(
      kind: GistKind.values.asNameMap()[json['kind']],
      text: json['text'] as String?,
      count: json['count'] as int? ?? 1,
      callOutcome: api.CallOutcome.values.asNameMap()[json['outcome']],
      callerId: json['caller'] as String?,
      repostOfAuthorId: json['repost_of'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MessageGist &&
      other.kind == kind &&
      other.text == text &&
      other.count == count &&
      other.callOutcome == callOutcome &&
      other.callerId == callerId &&
      other.repostOfAuthorId == repostOfAuthorId;

  @override
  int get hashCode =>
      Object.hash(kind, text, count, callOutcome, callerId, repostOfAuthorId);
}
