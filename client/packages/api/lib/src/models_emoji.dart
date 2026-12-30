// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Custom emoji: the deployment's own named images, typed between colons.
///
/// Split out of models.dart purely to stay under this repo's line budget; see
/// that file for how the pieces are recombined into one import.
library;

/// One of the deployment's own emoji.
///
/// The image is not carried here: it is fetched separately through
/// [SlimmApiEmoji.fetchCustomEmojiImage], the same way an attachment's or an
/// avatar's bytes are, because the bytes are content-addressed and far larger
/// than the metadata a list needs.
class CustomEmoji {
  const CustomEmoji({
    required this.id,
    required this.name,
    required this.uploaderId,
    required this.createdAt,
    this.sameImageAs,
    this.bot,
  });

  final String id;

  /// Lowercase a-z, 0-9 and underscore, normalised by the server on upload.
  /// It is what a member types between colons, without the colons.
  final String name;

  /// Who uploaded it. Null once that account has been deleted, exactly as
  /// [Message.authorId] is.
  final String? uploaderId;

  /// When it was added, unix milliseconds.
  final int createdAt;

  /// Only on an upload response: the name of an older emoji with identical
  /// image bytes. The new one was still added.
  final String? sameImageAs;

  /// Set on an emoji a bot brought along: only that bot writes it, and [name] is made up.
  final EmojiBot? bot;

  /// The Slack-convention shortcode a member types for this emoji.
  ///
  /// Kept here rather than at each render site so the one place that decides
  /// the delimiters is the one place a parser has to agree with.
  String get shortcode => ':$name:';

  factory CustomEmoji.fromJson(Map<String, dynamic> json) => CustomEmoji(
        id: json['id'] as String,
        name: json['name'] as String,
        uploaderId: json['uploader_id'] as String?,
        createdAt: json['created_at'] as int,
        sameImageAs: json['same_image_as'] as String?,
        bot: switch (json['bot']) {
          {'id': final String id, 'name': final String name} =>
            EmojiBot(id: id, name: name),
          _ => null,
        },
      );

  /// The wire form [CustomEmoji.fromJson] reads, for keeping the list on a device.
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'uploader_id': uploaderId,
        'created_at': createdAt,
        if (bot case final bot?) 'bot': {'id': bot.id, 'name': bot.name},
      };
}

/// The bot an emoji belongs to, and what that bot calls it.
class EmojiBot {
  const EmojiBot({required this.id, required this.name});

  final String id;
  final String name;
}

/// One image [SlimmApiEmoji.bulkUploadCustomEmoji] queues in a single
/// request: the raw bytes and the requested name, mirroring the single
/// [SlimmApiEmoji.uploadCustomEmoji]'s own two inputs.
class EmojiBulkImage {
  const EmojiBulkImage({required this.name, required this.bytes});

  final String name;
  final List<int> bytes;
}
