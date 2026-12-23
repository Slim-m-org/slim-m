// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's message drawn as it laid it out, instead of its text, embeds and
/// buttons (docs/discord-compat/client-commands.md). Every part is one this
/// app already draws elsewhere, so a link still shows where it leads and a
/// name is only a mention where it names somebody.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'accent_frame.dart';
import 'attachment_chip.dart';
import 'attachment_spoiler.dart';
import 'message_buttons.dart';
import 'message_layout_pictures.dart';
import 'message_layout_scope.dart';
import 'message_text.dart';

export 'message_layout_scope.dart';

/// The server allows no more either; a message must never be able to fill the
/// channel whatever server it came from.
const int _maxPieces = 40;

/// Under this width a button stands below its text instead of beside it.
const double _besideWidth = 300;

class MessageLayout extends StatelessWidget {
  const MessageLayout({super.key, required this.layout, required this.scope});

  final List<api.LayoutPiece> layout;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: kMessageColumnMax),
    child: _Pieces(layout, scope),
  );
}

/// All that [pieces] show, so that a frame whose content changed while it was
/// open is covered again.
String _contentOf(List<api.LayoutPiece> pieces) => [
  for (final piece in pieces)
    switch (piece) {
      api.LayoutText(:final content) => content,
      api.LayoutSection(:final texts, :final thumbnail, :final button) => [
        ...texts,
        if (thumbnail != null) pictureContent(thumbnail),
        ?button?.label,
      ].join('\n'),
      api.LayoutGallery(:final items) => items.map(pictureContent).join('\n'),
      api.LayoutFile(:final attachmentId) => attachmentId,
      api.LayoutContainer(:final pieces) => _contentOf(pieces),
      api.LayoutRow(:final row) => [
        for (final button in row.buttons) button.label,
        for (final option in row.select?.options ?? const <api.SelectChoice>[])
          option.label,
      ].join('\n'),
      api.LayoutDivider() => '',
    },
].join('\n');

class _Pieces extends StatelessWidget {
  const _Pieces(this.pieces, this.scope);

  final List<api.LayoutPiece> pieces;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final group in _grouped())
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s4),
          child: _draw(group),
        ),
    ],
  );

  /// One piece each, but rows that follow each other together: their buttons
  /// line up in columns only when they are drawn as one.
  List<List<api.LayoutPiece>> _grouped() {
    final groups = <List<api.LayoutPiece>>[];
    for (final piece in pieces.take(_maxPieces)) {
      if (piece is api.LayoutRow && groups.lastOrNull?.last is api.LayoutRow) {
        groups.last.add(piece);
      } else {
        groups.add([piece]);
      }
    }
    return groups;
  }

  Widget _draw(List<api.LayoutPiece> group) => switch (group.first) {
    api.LayoutText(:final content) => _LayoutBody(content, scope),
    final api.LayoutSection section => _Section(section, scope),
    api.LayoutGallery(:final items) => LayoutGalleryView(items, scope),
    final api.LayoutFile file => _File(
      file,
      scope,
      key: ValueKey(file.attachmentId),
    ),
    api.LayoutDivider(:final line, :final large) => _Divider(line, large),
    final api.LayoutContainer container => _Container(
      container,
      scope,
      key: ValueKey(_contentOf(container.pieces)),
    ),
    api.LayoutRow() => _Controls([
      for (final piece in group.cast<api.LayoutRow>()) piece.row,
    ], scope),
  };
}

class _LayoutBody extends StatelessWidget {
  const _LayoutBody(this.content, this.scope);

  final String content;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) => MessageBody(
    content: content,
    knownUsernames: scope.names.usernames,
    knownRoleNames: scope.names.roleNames,
    customEmoji: scope.names.customEmoji,
    maskedLinks: true,
    runnable: false,
  );
}

class _Controls extends StatelessWidget {
  const _Controls(this.rows, this.scope);

  final List<api.ComponentRow> rows;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) => MessageButtons(
    channelId: scope.channelId,
    messageId: scope.messageId,
    rows: rows,
    customEmoji: scope.names.customEmoji,
    unavailable: scope.unavailable,
  );
}

class _Section extends StatelessWidget {
  const _Section(this.section, this.scope);

  final api.LayoutSection section;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) {
    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s4,
      children: [for (final text in section.texts) _LayoutBody(text, scope)],
    );
    if (section.thumbnail case final picture?) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.s12,
        children: [
          Expanded(child: texts),
          LayoutThumbnail(picture, scope),
        ],
      );
    }
    final button = section.button;
    if (button == null) return texts;
    final control = _Controls([
      api.ComponentRow(buttons: [button]),
    ], scope);
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth < _besideWidth
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [texts, control],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s12,
              children: [
                Expanded(child: texts),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: control,
                ),
              ],
            ),
    );
  }
}

/// A file is shown as one, also when it is a picture; a gallery shows those.
class _File extends StatefulWidget {
  const _File(this.file, this.scope, {super.key});

  final api.LayoutFile file;
  final LayoutScope scope;

  @override
  State<_File> createState() => _FileState();
}

class _FileState extends State<_File> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final attachment = widget.scope.attachment(widget.file.attachmentId);
    if (attachment == null) return const SizedBox.shrink();
    final chip = AttachmentChip(attachment: attachment);
    if (!widget.file.spoiler) return chip;
    return AttachmentSpoilerCover(
      shown: _revealed,
      filename: attachment.filename,
      onReveal: () => setState(() => _revealed = true),
      child: chip,
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider(this.line, this.large);

  final bool line;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // The gap every piece has above it is already there.
    final space = large ? AppSpacing.s12 : AppSpacing.s4;
    return Padding(
      padding: EdgeInsets.only(top: space - AppSpacing.s4, bottom: space),
      child: line
          ? Divider(height: 1, thickness: 1, color: tokens.borderSubtle)
          : const SizedBox(width: double.infinity),
    );
  }
}

class _Container extends StatefulWidget {
  const _Container(this.container, this.scope, {super.key});

  final api.LayoutContainer container;
  final LayoutScope scope;

  @override
  State<_Container> createState() => _ContainerState();
}

class _ContainerState extends State<_Container> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final frame = AccentFrame(
      accent: widget.container.accent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s12,
          AppSpacing.s8,
          AppSpacing.s12,
          AppSpacing.s12,
        ),
        child: _Pieces(widget.container.pieces, widget.scope),
      ),
    );
    if (!widget.container.spoiler) return frame;
    return AttachmentSpoilerCover(
      shown: _revealed,
      filename: 'part of this message',
      onReveal: () => setState(() => _revealed = true),
      child: frame,
    );
  }
}
