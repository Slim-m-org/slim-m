// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small square picture beside a bot's text, in an embed as in a layout.
library;

import 'package:flutter/material.dart';

const double _edge = 80;

/// What the picture is laid out at before it is scaled down, so that the
/// button of one that failed to load has room.
const double kThumbnailTile = 160;

class ThumbnailFrame extends StatelessWidget {
  const ThumbnailFrame({super.key, required this.child});

  /// A square of [kThumbnailTile], or nothing.
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: _edge,
    child: FittedBox(child: child),
  );
}
