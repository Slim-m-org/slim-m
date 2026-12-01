// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Comment threads on canvas objects, the `canvas` tag.
extension SlimmApiCanvasComments on SlimmApi {
  /// Every commented object in [channelId], for the badges.
  Future<CanvasCommentCounts> canvasCommentCounts(String channelId) async {
    final json =
        await send('GET', '/channels/$channelId/canvas/comment-counts');
    return decodeShape(
      json,
      'GET /channels/$channelId/canvas/comment-counts',
      CanvasCommentCounts.fromJson,
    );
  }

  /// The thread on [objectId], oldest comment first.
  Future<CanvasCommentThread> canvasComments(
    String channelId,
    String objectId,
  ) async {
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/objects/$objectId/comments',
    );
    return decodeShape(
      json,
      'GET /channels/$channelId/canvas/objects/$objectId/comments',
      CanvasCommentThread.fromJson,
    );
  }

  /// Adds a comment. [id] is a UUIDv7 minted by the caller, so a retry after a
  /// lost answer returns the stored comment instead of adding a second.
  Future<CanvasComment> createCanvasComment(
    String channelId,
    String objectId, {
    required String id,
    required String body,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/objects/$objectId/comments',
      body: {'id': id, 'body': body},
    );
    return decodeShape(
      json,
      'POST /channels/$channelId/canvas/objects/$objectId/comments',
      CanvasComment.fromJson,
    );
  }

  /// Rewrites the caller's own comment.
  Future<CanvasComment> editCanvasComment(
    String channelId,
    String objectId,
    String commentId, {
    required String body,
  }) async {
    final json = await send(
      'PATCH',
      '/channels/$channelId/canvas/objects/$objectId/comments/$commentId',
      body: {'body': body},
    );
    return decodeShape(
      json,
      'PATCH /channels/$channelId/canvas/objects/$objectId/comments/$commentId',
      CanvasComment.fromJson,
    );
  }

  /// Deletes a comment: its author, or a canvas moderator.
  Future<void> deleteCanvasComment(
    String channelId,
    String objectId,
    String commentId,
  ) =>
      send(
        'DELETE',
        '/channels/$channelId/canvas/objects/$objectId/comments/$commentId',
      );

  /// Marks the thread on [objectId] resolved.
  Future<void> resolveCanvasComments(String channelId, String objectId) => send(
        'PUT',
        '/channels/$channelId/canvas/objects/$objectId/comment-resolution',
      );

  /// Reopens a resolved thread.
  Future<void> reopenCanvasComments(String channelId, String objectId) => send(
        'DELETE',
        '/channels/$channelId/canvas/objects/$objectId/comment-resolution',
      );
}
