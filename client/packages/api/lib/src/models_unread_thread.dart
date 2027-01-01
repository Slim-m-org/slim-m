// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A thread with replies this account has not read, from `GET /threads/unread`.
library;

import 'models_copied_mentions.dart';

/// Where it hangs, what it is about, and how much is new in it.
class UnreadThread {
  const UnreadThread({
    required this.id,
    required this.parentChannelId,
    required this.parentMessageId,
    required this.parentContent,
    required this.parentAuthorId,
    required this.unreadCount,
    required this.mentionCount,
    required this.firstUnreadMessageId,
    required this.latestSeq,
    required this.lastReplyAt,
    this.copiedMentions = const [],
  });

  /// The thread's own channel id.
  final String id;
  final String parentChannelId;
  final String parentMessageId;

  /// The start of the parent message's current text.
  final String parentContent;

  /// Null once the parent's author account is anonymized.
  final String? parentAuthorId;
  final int unreadCount;

  /// Unread replies that mention this account.
  final int mentionCount;

  /// The oldest unread reply, where opening the thread goes.
  final String firstUnreadMessageId;

  /// The thread's newest reply, which marking it read reaches.
  final int latestSeq;
  final int lastReplyAt;

  /// Whom [parentContent] means where it names people, for one copied from elsewhere.
  final List<CopiedMention> copiedMentions;

  factory UnreadThread.fromJson(Map<String, dynamic> json) => UnreadThread(
        id: json['id'] as String,
        parentChannelId: json['parent_channel_id'] as String,
        parentMessageId: json['parent_message_id'] as String,
        parentContent: json['parent_content'] as String,
        parentAuthorId: json['parent_author_id'] as String?,
        unreadCount: json['unread_count'] as int,
        mentionCount: json['mention_count'] as int,
        firstUnreadMessageId: json['first_unread_message_id'] as String,
        latestSeq: json['latest_seq'] as int,
        lastReplyAt: json['last_reply_at'] as int,
        copiedMentions: CopiedMention.listFrom(json['copied_mentions']),
      );
}
