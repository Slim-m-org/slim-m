// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the parts of a bot's layout share while they are drawn.
library;

import 'package:slimm_api/api.dart' as api;

import 'embed_card.dart' show EmbedNames;

/// What a layout is drawn with: the message it is on, and what its names and
/// pictures are looked up in.
class LayoutScope {
  const LayoutScope({
    required this.channelId,
    required this.messageId,
    required this.attachments,
    this.names = const EmbedNames(),
    this.unavailable = false,
  });

  final String channelId;
  final String messageId;
  final List<api.Attachment> attachments;
  final EmbedNames names;

  /// Disables every control, for a message whose bot is gone.
  final bool unavailable;

  api.Attachment? attachment(String? id) =>
      id == null ? null : attachments.where((one) => one.id == id).firstOrNull;
}

/// The attachments [layout] shows itself, which are then not listed below it.
Set<String> attachmentsInLayout(List<api.LayoutPiece> layout) => {
  for (final piece in layout)
    ...switch (piece) {
      api.LayoutFile(:final attachmentId) => {attachmentId},
      api.LayoutGallery(:final items) => {
        for (final item in items) ?item.attachmentId,
      },
      api.LayoutSection(:final thumbnail) => {?thumbnail?.attachmentId},
      api.LayoutContainer(:final pieces) => attachmentsInLayout(pieces),
      _ => const <String>{},
    },
};
