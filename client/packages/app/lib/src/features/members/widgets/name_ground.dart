// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a name lies on, so that its colour is made to read there: a row's fill
/// as well as the pane, and the picture under both.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// The rows a name is drawn in.
enum NameGround {
  message,

  /// A message that mentions the viewer.
  mention,

  /// A bot's answer that only the viewer sees.
  notice,

  member,

  /// A member ticked for something done to several.
  tickedMember;

  /// Every fill the row takes in turn, the pointer's included: a colour made
  /// for all of them stays the same when the row is hovered.
  List<Color> of(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isOverPicture = AppBackgroundScope.showingOf(context);
    Color pane(Color surface) =>
        isOverPicture ? hardestPane(tokens, surface) : surface;
    Color hovered() =>
        Color.alphaBlend(tokens.rowHoverFill, pane(tokens.surfaceBase));
    return switch (this) {
      message => [pane(tokens.surfaceBase), hovered()],
      mention => [tokens.mentionRowFill, hovered()],
      notice => [tokens.surfaceSunken],
      member => [pane(tokens.surfaceSunken), tokens.surfaceRaised],
      tickedMember => [tokens.accentSoft],
    };
  }
}
