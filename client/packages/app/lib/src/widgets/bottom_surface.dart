// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Marks [child] as standing at the bottom of the screen, so a floating
/// window rests above it (see `BottomSurfaces`).
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/bottom_surfaces.dart';

class BottomSurface extends StatefulWidget {
  const BottomSurface({super.key, required this.child});

  final Widget child;

  @override
  State<BottomSurface> createState() => _BottomSurfaceState();
}

class _BottomSurfaceState extends State<BottomSurface> {
  BottomSurfaces? _surfaces;

  @override
  void initState() {
    super.initState();
    final scope = context
        .getElementForInheritedWidgetOfExactType<UncontrolledProviderScope>()
        ?.widget;
    if (scope is UncontrolledProviderScope) {
      _surfaces = scope.container.read(bottomSurfacesProvider);
      _surfaces!.add(context);
    }
  }

  @override
  void dispose() {
    _surfaces?.remove(context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
