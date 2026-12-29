// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person's banner picture filling its box, wherever one is drawn: the band
/// of a card and a call tile. A gif that plays holds still while the window is unfocused or covered.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/animation_gate.dart';
import '../providers/banner_bytes.dart';

class BannerPicture extends ConsumerWidget {
  const BannerPicture({
    super.key,
    required this.userId,
    required this.updatedAt,
    required this.image,
    required this.fallback,
  });

  final String userId;
  final int updatedAt;

  /// How the bytes are decoded, so each place picks a size of its own.
  final ImageProvider Function(Uint8List bytes) image;

  /// Drawn while the picture loads and when it cannot be read.
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = ref
        .watch(bannerBytesProvider((userId: userId, updatedAt: updatedAt)))
        .valueOrNull;
    if (bytes == null) return fallback;
    return AnimationGate(
      child: Image(
        image: image(bytes),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (context, error, stack) => fallback,
      ),
    );
  }
}
