// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// Where the copy of a Discord message is.
class CopiedMessagePlace {
  const CopiedMessagePlace({
    required this.channelId,
    required this.messageId,
    this.threadParentChannelId,
  });

  final String channelId;
  final String messageId;

  /// For a message in a thread, the channel the thread is in.
  final String? threadParentChannelId;

  factory CopiedMessagePlace.fromJson(Map<String, dynamic> json) =>
      CopiedMessagePlace(
        channelId: json['channel_id'] as String,
        messageId: json['message_id'] as String,
        threadParentChannelId: json['thread_parent_channel_id'] as String?,
      );
}
