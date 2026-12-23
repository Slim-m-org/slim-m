// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's message as it laid it out: the pieces in the order they are read.
/// See docs/discord-compat/client-commands.md.
library;

import 'models_components.dart';
import 'models_embeds.dart';

sealed class LayoutPiece {
  const LayoutPiece();

  /// Null for a kind this build does not know.
  static LayoutPiece? fromJson(Map<String, dynamic> json) =>
      switch (json['type']) {
        'text' => LayoutText(json['content'] as String),
        'section' => LayoutSection(
            texts: (json['texts'] as List<dynamic>).cast<String>(),
            thumbnail: switch (json['thumbnail']) {
              final Map<String, dynamic> one => LayoutPicture.fromJson(one),
              _ => null,
            },
            button: switch (json['button']) {
              final Map<String, dynamic> one => MessageButton.fromJson(one),
              _ => null,
            },
          ),
        'gallery' => LayoutGallery([
            for (final one in json['items'] as List<dynamic>)
              LayoutPicture.fromJson(one as Map<String, dynamic>),
          ]),
        'file' => LayoutFile(
            attachmentId: json['attachment_id'] as String,
            spoiler: json['spoiler'] as bool? ?? false,
          ),
        'divider' => LayoutDivider(
            line: json['line'] as bool? ?? true,
            large: json['large'] as bool? ?? false,
          ),
        'container' => switch (listFromJson(json['pieces'])) {
            [] => null,
            final pieces => LayoutContainer(
                pieces: pieces,
                accent: EmbedAccent.fromWire(json['accent'] as String?),
                spoiler: json['spoiler'] as bool? ?? false,
              ),
          },
        'row' => LayoutRow(ComponentRow.fromJson(json)),
        _ => null,
      };

  /// Empty where one of them is unknown: the message is then drawn from its
  /// flat form, which says all of it.
  static List<LayoutPiece> listFromJson(Object? json) {
    final pieces = [
      for (final one in json as List<dynamic>? ?? const [])
        fromJson(one as Map<String, dynamic>),
    ];
    return pieces.contains(null) ? const [] : pieces.cast<LayoutPiece>();
  }
}

class LayoutText extends LayoutPiece {
  const LayoutText(this.content);

  final String content;
}

/// One to three texts with a small picture or a button beside them.
class LayoutSection extends LayoutPiece {
  const LayoutSection({required this.texts, this.thumbnail, this.button});

  final List<String> texts;
  final LayoutPicture? thumbnail;
  final MessageButton? button;
}

class LayoutGallery extends LayoutPiece {
  const LayoutGallery(this.items);

  final List<LayoutPicture> items;
}

/// One of the message's own attachments, shown here instead of below it.
class LayoutFile extends LayoutPiece {
  const LayoutFile({required this.attachmentId, this.spoiler = false});

  final String attachmentId;
  final bool spoiler;
}

class LayoutDivider extends LayoutPiece {
  const LayoutDivider({this.line = true, this.large = false});

  final bool line;
  final bool large;
}

/// A frame around other pieces.
class LayoutContainer extends LayoutPiece {
  const LayoutContainer({
    required this.pieces,
    this.accent,
    this.spoiler = false,
  });

  final List<LayoutPiece> pieces;
  final EmbedAccent? accent;
  final bool spoiler;
}

class LayoutRow extends LayoutPiece {
  const LayoutRow(this.row);

  final ComponentRow row;
}

/// A picture of the message's own ([attachmentId]) or one elsewhere, whose
/// address only the server knows ([imageToken]).
class LayoutPicture {
  const LayoutPicture({
    this.attachmentId,
    this.imageToken,
    this.description,
    this.spoiler = false,
  });

  final String? attachmentId;
  final String? imageToken;

  /// Read out by a screen reader.
  final String? description;
  final bool spoiler;

  factory LayoutPicture.fromJson(Map<String, dynamic> json) => LayoutPicture(
        attachmentId: json['attachment_id'] as String?,
        imageToken: json['image_token'] as String?,
        description: json['description'] as String?,
        spoiler: json['spoiler'] as bool? ?? false,
      );
}
