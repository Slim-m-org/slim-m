// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a theme looks like to a preview: its name, author, colours and, for a
/// theme that brings one, its picture with the fade the app paints it at.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

@immutable
class ThemeLook {
  const ThemeLook({
    required this.id,
    required this.name,
    required this.tokens,
    this.author,
    this.picture,
    this.dim = kBackgroundDefaultDim,
    this.isSpaceDefault = false,
  });

  final String id;
  final String name;
  final AppTokens tokens;
  final String? author;
  final ImageProvider? picture;

  /// How far the app fades [picture] toward the base surface.
  final double dim;
  final bool isSpaceDefault;
}
