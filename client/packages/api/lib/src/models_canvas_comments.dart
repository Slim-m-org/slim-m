// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Comment threads pinned to canvas objects (decision 0146).
library;

/// One comment on a canvas object.
class CanvasComment {
  const CanvasComment({
    required this.id,
    required this.channelId,
    required this.objectId,
    required this.authorId,
    required this.body,
    required this.createdAt,
    this.editedAt,
    this.mentions = const [],
  });

  final String id;
  final String channelId;
  final String objectId;

  /// Null once the author's account is gone.
  final String? authorId;
  final String body;
  final int createdAt;

  /// Null until the body is edited.
  final int? editedAt;

  /// Members the body mentions, after the view and block rules.
  final List<String> mentions;

  factory CanvasComment.fromJson(Map<String, dynamic> json) => CanvasComment(
        id: json['id'] as String,
        channelId: json['channel_id'] as String,
        objectId: json['object_id'] as String,
        authorId: json['author_id'] as String?,
        body: json['body'] as String,
        createdAt: (json['created_at'] as num).toInt(),
        editedAt: (json['edited_at'] as num?)?.toInt(),
        mentions: [
          for (final id in (json['mentions'] as List<dynamic>? ?? const []))
            id as String,
        ],
      );
}

/// An object's whole thread, with the state version it was read at.
class CanvasCommentThread {
  const CanvasCommentThread({
    required this.comments,
    required this.resolved,
    this.version = 0,
  });

  /// Oldest first.
  final List<CanvasComment> comments;
  final bool resolved;

  /// 0 from a server that sends none.
  final int version;

  factory CanvasCommentThread.fromJson(Map<String, dynamic> json) =>
      CanvasCommentThread(
        comments: [
          for (final c in json['comments'] as List<dynamic>)
            CanvasComment.fromJson(c as Map<String, dynamic>),
        ],
        resolved: json['resolved'] as bool,
        version: (json['version'] as num?)?.toInt() ?? 0,
      );
}

/// How many live comments one object holds, and whether its thread is resolved.
class CanvasCommentCount {
  const CanvasCommentCount({
    required this.objectId,
    required this.count,
    required this.resolved,
  });

  final String objectId;
  final int count;
  final bool resolved;
}

/// Every commented object in a channel, with the state version it was read at.
class CanvasCommentCounts {
  const CanvasCommentCounts({required this.objects, this.version = 0});

  final List<CanvasCommentCount> objects;

  /// 0 from a server that sends none.
  final int version;

  factory CanvasCommentCounts.fromJson(Map<String, dynamic> json) =>
      CanvasCommentCounts(
        objects: [
          for (final o in json['objects'] as List<dynamic>)
            CanvasCommentCount(
              objectId: (o as Map<String, dynamic>)['object_id'] as String,
              count: (o['count'] as num).toInt(),
              resolved: o['resolved'] as bool,
            ),
        ],
        version: (json['version'] as num?)?.toInt() ?? 0,
      );
}
