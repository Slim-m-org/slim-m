// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Reactions on a message: adding, removing, listing and clearing them.
extension SlimmApiReactions on SlimmApi {
  /// Reacts to a message with one [emoji]. Idempotent: reacting twice with
  /// the same emoji leaves one reaction. [emoji] is user content, never
  /// chrome, so it is a plain runtime string rather than a literal in source.
  ///
  /// The server keys the reaction on the string, not on a codepoint: it takes
  /// any non-empty run under 64 bytes (`MAX_EMOJI_BYTES`, `store/reactions.rs`)
  /// and hands it back verbatim in every summary. So one of the deployment's
  /// own emoji rides here as its `:shortcode:`, at most 34 bytes, and the
  /// colons stay unescaped in the path because they are legal there.
  Future<void> addReaction({
    required String messageId,
    required String emoji,
  }) =>
      send(
        'PUT',
        '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
        expectNoContent: true,
      );

  /// Removes the caller's own reaction of one [emoji] from a message.
  /// Idempotent: removing a reaction that is not there succeeds, since the
  /// caller's intent already holds.
  Future<void> removeReaction({
    required String messageId,
    required String emoji,
  }) =>
      send(
        'DELETE',
        '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
        expectNoContent: true,
      );

  /// Takes other people's reactions off a message, which needs the right to
  /// manage messages: every one, those of one [emoji], those of one [userId].
  Future<void> clearReactions({
    required String messageId,
    String? emoji,
    String? userId,
  }) =>
      send(
        'DELETE',
        '/messages/$messageId/reactions',
        query: {
          if (emoji != null) 'emoji': emoji,
          if (userId != null) 'user_id': userId,
        },
        expectNoContent: true,
      );

  /// Who left [emoji] on a message, oldest first, as the caller may see them:
  /// a reactor the caller has blocked is left out, exactly as the tally leaves
  /// them out of the count. [after] is a previous page's `nextCursor`.
  Future<ReactionUsersPage> listReactionUsers({
    required String messageId,
    required String emoji,
    int? limit,
    String? after,
  }) async {
    final json = await send(
      'GET',
      '/messages/$messageId/reactions/${Uri.encodeComponent(emoji)}',
      query: {
        if (limit != null) 'limit': '$limit',
        if (after != null) 'after': after,
      },
    );
    return ReactionUsersPage.fromJson(json as Map<String, dynamic>);
  }
}
