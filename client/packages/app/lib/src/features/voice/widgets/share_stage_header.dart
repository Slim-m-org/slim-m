// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The top of a shared screen's tile: whose it is at the left, its controls at the right.
///
/// The lower edge is the pen bar's alone, which a caption below it would push up over the picture.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// The room beside the controls, at text scale 1, under which the caption goes beneath them.
const double _besideFrom = 180;

class ShareStageHeader extends StatelessWidget {
  const ShareStageHeader({
    super.key,
    required this.controls,
    required this.caption,
  });

  /// Takes no width while it is hidden, which hands the whole line to the caption.
  final Widget controls;
  final Widget? caption;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: CustomMultiChildLayout(
      delegate: _HeaderLayout(
        besideFrom: MediaQuery.textScalerOf(context).scale(_besideFrom),
      ),
      children: [
        LayoutId(id: _Part.controls, child: controls),
        if (caption case final caption?)
          LayoutId(id: _Part.caption, child: caption),
      ],
    ),
  );
}

enum _Part { controls, caption }

class _HeaderLayout extends MultiChildLayoutDelegate {
  _HeaderLayout({required this.besideFrom});

  final double besideFrom;

  @override
  void performLayout(Size size) {
    final controls = layoutChild(
      _Part.controls,
      BoxConstraints(maxWidth: size.width),
    );
    positionChild(_Part.controls, Offset(size.width - controls.width, 0));
    if (!hasChild(_Part.caption)) return;
    final room = controls.width == 0
        ? size.width
        : size.width - controls.width - AppSpacing.s8;
    final beside = controls.width == 0 || room >= besideFrom;
    final caption = layoutChild(
      _Part.caption,
      BoxConstraints(maxWidth: beside ? room : size.width),
    );
    final top = beside
        ? math.max(0.0, (controls.height - caption.height) / 2)
        : controls.height + AppSpacing.s4;
    // A tile too short for both keeps its controls; the caption is put out of sight, not over the bar.
    final fits = top + caption.height <= size.height;
    positionChild(
      _Part.caption,
      Offset(0, fits ? top : -caption.height - AppSpacing.s48),
    );
  }

  @override
  bool shouldRelayout(_HeaderLayout old) => old.besideFrom != besideFrom;
}
