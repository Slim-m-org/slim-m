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
      return _orNull(_ofFiles(files), repostOf: repostOf);
    }
    if (message.appSurface != null) {
      return MessageGist(kind: GistKind.app, repostOfAuthorId: repostOf);
    }
    final embed = message.embeds.firstOrNull;
    if (embed != null) {
      return _orNull(_ofEmbed(embed), repostOf: repostOf);
    }
    return repostOf == null ? null : MessageGist(repostOfAuthorId: repostOf);
  }

  /// [held] once a message's embeds became [embeds]; what outranks an embed stays.
  static MessageGist? withEmbeds(MessageGist? held, List<api.Embed> embeds) {
    if (held?.kind != null && held!.kind != GistKind.embed) return held;
    final embed = embeds.firstOrNull;
    return _orNull(
      embed == null ? null : _ofEmbed(embed),
      repostOf: held?.repostOfAuthorId,
    );
  }

  /// [held] once a message's files became [files]; a call or a poll stays.
  static MessageGist? withAttachments(
    MessageGist? held,
    List<api.Attachment> files,
  ) {
    final kind = held?.kind;
    if (kind == GistKind.call || kind == GistKind.poll) return held;
    if (files.isEmpty && !_fileKinds.contains(kind)) return held;
    return _orNull(
      files.isEmpty ? null : _ofFiles(files),
      repostOf: held?.repostOfAuthorId,
    );
  }

  /// What a frame says over what is [held]: a frame leaves out what it did not change.
  static MessageGist? over(MessageGist? held, MessageGist? next) =>
      next == null || held == null
          ? next ?? held
          : _orNull(
              next.kind == null ? held : next,
              repostOf: next.repostOfAuthorId ?? held.repostOfAuthorId,
            );

  static const _fileKinds = {
    GistKind.photo,
    GistKind.video,
    GistKind.voice,
    GistKind.file,
    GistKind.files,
  };

  static MessageGist? _orNull(MessageGist? gist, {required String? repostOf}) =>
      gist?.kind == null && repostOf == null
          ? null
          : MessageGist(
              kind: gist?.kind,
              text: gist?.text,
              count: gist?.count ?? 1,
              callOutcome: gist?.callOutcome,
              callerId: gist?.callerId,
              repostOfAuthorId: repostOf,
            );

  static MessageGist _ofFiles(List<api.Attachment> files) {
    final only = files.length == 1 ? files.single : null;
    return MessageGist(
      kind: only == null ? GistKind.files : _kindOf(only),
      text: only == null || only.spoiler ? null : only.filename,
      count: files.length,
    );
  }

  static MessageGist _ofEmbed(api.Embed embed) => MessageGist(
        kind: GistKind.embed,
        text: embed.title ?? embed.description ?? embed.authorName,
      );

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
