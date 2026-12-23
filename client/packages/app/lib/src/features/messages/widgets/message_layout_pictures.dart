// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pictures of a bot's layout: the message's own files, or ones elsewhere
/// that only ever come through the server.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'attachment_spoiler.dart';
import 'attachment_view.dart';
import 'message_layout_scope.dart';
import 'proxied_image.dart';

const int _maxPictures = 10;

/// Under this width a third column would leave tiles too small to tell apart.
const double _threeColumns = 420;

const double _thumbnailEdge = 80;

/// What a thumbnail is laid out at before it is scaled down, so that the
/// button of one that failed to load has room.
const double _thumbnailTile = 160;

class LayoutGalleryView extends StatelessWidget {
  const LayoutGalleryView(this.items, this.scope, {super.key});

  final List<api.LayoutPicture> items;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) {
    final shown = items.take(_maxPictures).toList(growable: false);
    if (shown.isEmpty) return const SizedBox.shrink();
    if (shown.length == 1) {
      final only = shown.single;
      return _Picture(only, scope, key: ValueKey(pictureContent(only)));
    }
    final siblings = [
      for (final item in shown)
        if (_own(item, scope) case final own?)
          if (isInlineImage(own.contentType)) own,
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = AppSpacing.s4;
        final columns =
            shown.length == 2 ||
                shown.length == 4 ||
                constraints.maxWidth < _threeColumns
            ? 2
            : 3;
        const fullEdge = (kInlineImageMax - gap) / 2;
        final fitted = (constraints.maxWidth - gap * (columns - 1)) / columns;
        // Whole pixels, so a tile is never resampled once more by the draw.
        final edge = (fitted < fullEdge ? fitted : fullEdge).floorToDouble();
        return SizedBox(
          width: edge * columns + gap * (columns - 1),
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (place, item) in shown.indexed)
                _Picture(
                  item,
                  scope,
                  key: ValueKey((place, pictureContent(item))),
                  tileEdge: edge,
                  siblings: siblings,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A small picture beside a section's texts.
class LayoutThumbnail extends StatelessWidget {
  const LayoutThumbnail(this.picture, this.scope, {super.key});

  final api.LayoutPicture picture;
  final LayoutScope scope;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: _thumbnailEdge,
    child: FittedBox(
      child: _Picture(
        picture,
        scope,
        key: ValueKey(pictureContent(picture)),
        tileEdge: _thumbnailTile,
      ),
    ),
  );
}

/// The message's own file behind [picture], hidden where the layout hides it.
api.Attachment? _own(api.LayoutPicture picture, LayoutScope scope) {
  final own = scope.attachment(picture.attachmentId);
  return own != null && picture.spoiler ? own.asSpoiler : own;
}

/// Tells one picture from another. A cover belongs to what is behind it, so a
/// picture put in the place of a shown one starts out covered.
String pictureContent(api.LayoutPicture picture) =>
    picture.attachmentId ?? picture.imageToken ?? picture.description ?? '';

class _Picture extends StatefulWidget {
  const _Picture(
    this.picture,
    this.scope, {
    super.key,
    this.tileEdge,
    this.siblings = const [],
  });

  final api.LayoutPicture picture;
  final LayoutScope scope;
  final double? tileEdge;
  final List<api.Attachment> siblings;

  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final picture = widget.picture;
    if (_own(picture, widget.scope) case final own?) {
      return AttachmentView(
        attachment: own,
        siblings: widget.siblings,
        messageId: widget.scope.messageId,
        tileEdge: widget.tileEdge,
        description: picture.description,
      );
    }
    final token = picture.imageToken;
    final lost = _NotLoaded(picture.description, widget.tileEdge);
    if (token == null) return lost;
    final view = ProxiedImage(
      token: token,
      description: picture.description,
      tileEdge: widget.tileEdge,
      lost: lost,
    );
    if (!picture.spoiler) return view;
    return AttachmentSpoilerCover(
      shown: _revealed,
      // Its description would say what the cover hides.
      filename: 'a picture',
      onReveal: () => setState(() => _revealed = true),
      child: view,
    );
  }
}

/// A picture the server does not load; what it shows may still be described.
class _NotLoaded extends StatelessWidget {
  const _NotLoaded(this.description, this.tileEdge);

  final String? description;
  final double? tileEdge;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final said = description ?? 'This picture cannot be shown.';
    final edge = tileEdge;
    final icon = Icon(
      AppIcons.imageMissing,
      size: edge == null ? AppSizes.icon16 : AppSizes.icon28,
      color: tokens.textSecondary,
    );
    if (edge == null) {
      return Row(
        spacing: AppSpacing.s8,
        children: [
          icon,
          Expanded(
            child: Text(
              said,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        ],
      );
    }
    return Semantics(
      image: true,
      label: said,
      child: Container(
        width: edge,
        height: edge,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tokens.stripe,
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: icon,
      ),
    );
  }
}
