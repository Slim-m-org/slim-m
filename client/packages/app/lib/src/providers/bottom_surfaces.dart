// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands at the bottom of the screen right now, such as the composer, a call strip or a call dock.
///
/// The game window rests above all of it, so it asks one place how high that reaches
/// instead of adding up each surface's own number.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class BottomSurfaces {
  final _surfaces = <BuildContext>{};

  void add(BuildContext surface) => _surfaces.add(surface);

  void remove(BuildContext surface) => _surfaces.remove(surface);

  /// How far above the bottom of [layer] the highest surface reaches, in [layer]'s own coordinates.
  double reachIn(RenderBox layer) {
    var reach = 0.0;
    for (final surface in _surfaces) {
      final box = surface.mounted ? surface.findRenderObject() : null;
      if (box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          box.size.isEmpty) {
        continue;
      }
      final top = layer.globalToLocal(box.localToGlobal(Offset.zero)).dy;
      final above = layer.size.height - top;
      if (above > reach) reach = above;
    }
    return reach;
  }
}

final bottomSurfacesProvider = Provider<BottomSurfaces>(
  (ref) => BottomSurfaces(),
);
