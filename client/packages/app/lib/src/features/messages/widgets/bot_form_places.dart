// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Brings a part of a bot's form into sight, and the focus into it, once the
/// change that asks for it is laid out.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

void showFormPlace(GlobalKey place) => _afterLayout(place, (there) {
  // Each scrolls in one direction only; the start wins where not all of it fits.
  for (final policy in const [
    ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ScrollPositionAlignmentPolicy.keepVisibleAtStart,
  ]) {
    unawaited(
      Scrollable.ensureVisible(
        there,
        duration: AppMotion.reduced(there, AppMotion.fast),
        alignmentPolicy: policy,
      ),
    );
  }
});

/// Focuses the first thing in [place] that takes it.
void focusFormPlace(GlobalKey place) => _afterLayout(place, (there) {
  final nodes = FocusScope.of(there).traversalDescendants;
  nodes
      .where((node) => _isInside(node.context, there))
      .firstOrNull
      ?.requestFocus();
});

bool _isInside(BuildContext? inner, BuildContext outer) {
  var isInside = false;
  inner?.visitAncestorElements((above) {
    isInside = above == outer;
    return !isInside;
  });
  return isInside;
}

void _afterLayout(GlobalKey place, void Function(BuildContext there) then) =>
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final there = place.currentContext;
      if (there != null && there.mounted) then(there);
    });
