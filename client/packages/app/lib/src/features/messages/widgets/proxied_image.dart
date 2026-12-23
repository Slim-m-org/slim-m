// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture from elsewhere on a bot's message. Only the server knows its
/// address: the app redeems an opaque token, so nobody's reader learns who
/// looked. The same plumbing `LinkPreviewCard` uses.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../widgets/animation_gate.dart';
import '../../../widgets/image_decode.dart';
import '../providers/attachment_preview_quality.dart';
import '../providers/link_preview.dart';
import '../providers/media_preferences.dart';
import 'attachment_reveal.dart';
import 'attachment_view.dart' show kInlineImageMax;
import 'cover_resize_image.dart';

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
              ),
      );
    }
    if (bytes == null) return const SizedBox.shrink();
    return _framed(
      const BoxConstraints(
        maxWidth: kInlineImageMax,
        maxHeight: kInlineImageMax,
      ),
      _image(ResizeImage(BoundedMemoryImage(bytes), width: decodeWidth)),
    );
  }

  Widget _image(ImageProvider picture) => AnimationGate(
    child: Image(
      image: picture,
      fit: BoxFit.cover,
      semanticLabel: widget.description,
      errorBuilder: (context, error, stackTrace) {
        _onBroken();
        return const SizedBox.shrink();
      },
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
