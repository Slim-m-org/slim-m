// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture from elsewhere on a bot's message. Only the server knows its
/// address: the app redeems an opaque token, so nobody's reader learns who
/// looked. The same plumbing `LinkPreviewCard` uses.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../widgets/animation_gate.dart';
import '../../../widgets/image_decode.dart';
import '../providers/attachment_preview_quality.dart';
import '../providers/link_preview.dart';
import '../providers/media_preferences.dart';
import 'attachment_reveal.dart';
import 'attachment_view.dart' show kInlineImageMax;
import '../../../widgets/cover_resize_image.dart';
import 'fullscreen_image_viewer.dart';
import 'steady_picture_box.dart';

class ProxiedImage extends ConsumerStatefulWidget {
  const ProxiedImage({
    super.key,
    required this.token,
    this.description,
    this.tileEdge,
    this.lost,
  });

  final String token;

  /// Read out by a screen reader.
  final String? description;

  /// Draws a square of this edge, cropped to fill, that holds its place while
  /// the picture is on its way. Null draws it at its own shape.
  final double? tileEdge;

  /// Stands in for a picture that did not load. Without it nothing does.
  final Widget? lost;

  @override
  ConsumerState<ProxiedImage> createState() => _ProxiedImageState();
}

class _ProxiedImageState extends ConsumerState<ProxiedImage> {
  bool _revealed = false;

  final Object _heroTag = Object();

  /// The bytes came and are no picture.
  bool _broken = false;

  @override
  void didUpdateWidget(ProxiedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.token != widget.token) _broken = false;
  }

  void _onBroken() {
    if (_broken || widget.lost == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _broken = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final edge = widget.tileEdge;
    final autoDownload = ref.watch(mediaAutoDownloadControllerProvider);
    if (autoDownload == MediaAutoDownload.manual && !_revealed) {
      return AttachmentRevealTile(
        icon: AppIcons.image,
        line: 'Tap to load image',
        caption: 'Embed image',
        maxEdge: edge ?? kInlineImageMax,
        tileEdge: edge,
        onReveal: () => setState(() => _revealed = true),
      );
    }
    final previewScale = ref
        .watch(attachmentPreviewQualityControllerProvider)
        .decodeScale;
    final decodeWidth = decodeEdge(
      context,
      edge ?? kInlineImageMax,
      scale: previewScale,
    );
    final loaded = ref.watch(linkPreviewImageBytesProvider(widget.token));
    final bytes = loaded.valueOrNull;
    final gone = _broken || (bytes == null && !loaded.isLoading);
    if (widget.lost case final lost? when gone) return lost;
    if (edge != null) {
      return _framed(
        BoxConstraints.tight(Size.square(edge)),
        bytes == null
            ? const SizedBox.expand()
            : _image(
                CoverResizeImage(BoundedMemoryImage(bytes), edge: decodeWidth),
                bytes,
              ),
      );
    }
    final size = bytes == null
        ? seenPictureSize(widget.token)
        : rememberPictureSize(widget.token, bytes, decodeWidth: decodeWidth);
    if (bytes == null && (size == null || !loaded.isLoading)) {
      return const SizedBox.shrink();
    }
    return _framed(
      const BoxConstraints(
        maxWidth: kInlineImageMax,
        maxHeight: kInlineImageMax,
      ),
      bytes == null
          ? SteadyPictureBox(size: size!, child: const SizedBox.expand())
          : _image(SizedPicture(bytes, width: decodeWidth), bytes, size: size),
    );
  }

  void _open(Uint8List bytes) {
    final kind = _kindOf(bytes);
    unawaited(
      showFullscreenImage(
        context,
        images: [
          api.Attachment(
            id: widget.token,
            filename: '${_nameFor(widget.description)}.$kind',
            contentType: 'image/$kind',
            size: bytes.length,
          ),
        ],
        index: 0,
        bytes: bytes,
        heroTag: _heroTag,
        isWhole: true,
      ),
    );
  }

  Widget _image(ImageProvider picture, Uint8List bytes, {Size? size}) => Hero(
    tag: _heroTag,
    child: AnimationGate(
      child: Image(
        image: picture,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stackTrace) {
          _onBroken();
          return const SizedBox.shrink();
        },
        // Only what was drawn opens.
        frameBuilder: (context, child, frame, _) => frame == null
            ? SteadyPictureBox.maybe(size: size, child: child)
            : _opening(child, bytes),
      ),
    ),
  );

  Widget _opening(Widget child, Uint8List bytes) => Semantics(
    container: true,
    image: true,
    button: true,
    label: widget.description ?? 'Picture',
    onTap: () => _open(bytes),
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        excludeFromSemantics: true,
        onTap: () => _open(bytes),
        child: child,
      ),
    ),
  );

  Widget _framed(BoxConstraints constraints, Widget child) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.control),
      child: ConstrainedBox(
        constraints: constraints,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// The viewer's title, read out there and the name it is saved under: what the bot said it shows.
String _nameFor(String? description) {
  final said = (description ?? '')
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]+'), ' ')
      .trim();
  return said.isEmpty ? 'picture' : said.characters.take(80).string.trim();
}

/// What a picture's first bytes say it is, for the name it is saved under.
String _kindOf(Uint8List bytes) => switch (bytes) {
  [0x89, 0x50, 0x4E, 0x47, ...] => 'png',
  [0x47, 0x49, 0x46, ...] => 'gif',
  [0x52, 0x49, 0x46, 0x46, ...] => 'webp',
  _ => 'jpeg',
};
