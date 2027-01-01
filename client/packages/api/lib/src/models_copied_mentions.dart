// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whom a text copied from elsewhere means where it names somebody.
library;

/// A piece of a copied text that names a person, and who that is here now.
class CopiedMention {
  const CopiedMention({
    required this.userId,
    required this.start,
    required this.text,
  });

  final String userId;

  /// Where it begins, in UTF-16 units like any index into a `String`.
  final int start;

  /// What stands there, such as `\@Ann`.
  final String text;

  /// Every one in [json], a list that an older server leaves out.
  static List<CopiedMention> listFrom(Object? json) => [
        if (json is List)
          for (final one in json)
            if (one
                case {
                  'user_id': final String userId,
                  'start': final int start,
                  'text': final String text,
                })
              CopiedMention(userId: userId, start: start, text: text),
      ];

  Map<String, Object> toJson() =>
      {'user_id': userId, 'start': start, 'text': text};

  @override
  bool operator ==(Object other) =>
      other is CopiedMention &&
      other.userId == userId &&
      other.start == start &&
      other.text == text;

  @override
  int get hashCode => Object.hash(userId, start, text);
}
