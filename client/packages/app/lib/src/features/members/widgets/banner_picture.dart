// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person's banner, or the picture on their call tile, filling its box
/// wherever one is drawn: the band of a card and a call tile. A gif that plays holds still while the window is unfocused or covered.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/animation_gate.dart';
import '../providers/banner_bytes.dart';

class BannerPicture extends ConsumerStatefulWidget {
  const BannerPicture({
    super.key,
    required this.userId,
    required this.updatedAt,
    required this.image,
    required this.fallback,
    this.ofCallTile = false,
  });

  final String userId;
  final int updatedAt;

  /// Whether this is the call tile's own picture rather than the banner.
  final bool ofCallTile;

  /// How the bytes are decoded, so each place picks a size of its own.
  final ImageProvider Function(Uint8List bytes) image;

  /// Drawn while the picture loads and when it cannot be read.
  final Widget fallback;

  @override
  ConsumerState<BannerPicture> createState() => _BannerPictureState();
}

class _BannerPictureState extends ConsumerState<BannerPicture> {
  /// The picture last shown, kept up while its replacement is on the way.
  Uint8List? _held;

  @override
  void didUpdateWidget(BannerPicture old) {
    super.didUpdateWidget(old);
    if (old.userId != widget.userId) _held = null;
  }

  @override
  Widget build(BuildContext context) {
    final picture = widget.ofCallTile
        ? callTilePictureBytesProvider
        : bannerBytesProvider;
    final read = ref.watch(
      picture((userId: widget.userId, updatedAt: widget.updatedAt)),
    );
    final bytes = read.isLoading ? _held : read.valueOrNull;
    _held = bytes;
    if (bytes == null) return widget.fallback;
    return AnimationGate(
      child: Image(
        image: widget.image(bytes),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (context, error, stack) => widget.fallback,
      ),
    );
  }
}
