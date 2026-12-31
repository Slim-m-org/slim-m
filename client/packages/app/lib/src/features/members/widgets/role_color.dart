// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A role's display colour: any colour a role manager chose (decision 0176), or
/// none, which every surface draws as the same neutral grey dot, the way Discord
/// leaves an uncoloured role grey.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart'
    show AppListRow, AppTokens, mixForContrast;

/// A colour a role can wear, with the name a screen reader says for it.
typedef RolePaletteEntry = ({Color color, String name});

/// The quick choices, which are also what an app without exact colours shows:
/// as many entries as the server's `ROLE_COLOR_COUNT`, in the order the
/// server's stored indices name them. Kept apart from `AppAvatar`'s tints so a
/// role dot never reads as an avatar.
const List<RolePaletteEntry> rolePalette = [
  (color: Color(0xFFC9A227), name: 'Gold'),
  (color: Color(0xFF58B4D8), name: 'Sky'),
  (color: Color(0xFF7A8FA6), name: 'Slate'),
  (color: Color(0xFF8A6FA8), name: 'Violet'),
  (color: Color(0xFF6FA88A), name: 'Sage'),
  (color: Color(0xFFA87A6F), name: 'Clay'),
  (color: Color(0xFFC75B5B), name: 'Red'),
  (color: Color(0xFFD08A3E), name: 'Orange'),
  (color: Color(0xFFC46FA0), name: 'Pink'),
  (color: Color(0xFF4FA3A0), name: 'Teal'),
  (color: Color(0xFFA8A8A8), name: 'Neutral'),
];

/// The palette's neutral, for a role that is white, grey or black elsewhere.
/// A name in it reads as ordinary text does, light on dark and dark on light.
const int neutralRoleIndex = 10;

/// A role's colour as the server keeps it: any [rgb], or one of [rolePalette]
/// by [index], or neither. With an [rgb] the [index] is only the nearest one.
typedef RoleColour = ({int? index, int? rgb});

const RoleColour noRoleColour = (index: null, rgb: null);

extension RoleColourOfRole on api.Role {
  RoleColour get colour => (index: color, rgb: colorRgb);
}

extension RoleColourOfCopiedRole on api.CopiedRole {
  RoleColour get colour => (index: color, rgb: colorRgb);
}

extension RoleColoursOfProfile on api.UserProfile {
  /// The colour of the role at [at] in `roles`.
  RoleColour roleColourAt(int at) => (
    index: roleColors.elementAtOrNull(at),
    rgb: roleColorsRgb.elementAtOrNull(at),
  );
}

/// WCAG AA for body text, which a coloured name still is.
const double _nameTextRatio = 4.5;

/// Enough to find a dot on its surface, and little enough to leave the palette
/// as it is.
const double _dotRatio = 2;

/// The palette index a role manager chose, or null for none, an exact colour
/// or one out of range.
int? chosenRoleIndex(RoleColour colour) => switch (colour) {
  (rgb: _?, index: _) => null,
  (rgb: null, :final index?) when index >= 0 && index < rolePalette.length =>
    index,
  _ => null,
};

/// The colour a role manager chose for a role, or null when nobody has.
Color? chosenRoleColor(RoleColour colour) => switch (colour.rgb) {
  final rgb? => Color(0xFF000000 | rgb),
  null => switch (chosenRoleIndex(colour)) {
    final index? => rolePalette[index].color,
    null => null,
  },
};

/// A role's dot on [grounds], admin and member surfaces alike.
Color roleDotColor(RoleColour colour, AppTokens tokens, List<Color> grounds) =>
    switch (chosenRoleColor(colour)) {
      final chosen? => mixForContrast(chosen, grounds, minRatio: _dotRatio),
      null => tokens.borderStrong,
    };

/// A name in a role's [colour] on [grounds], moved just far enough to read;
/// null keeps the default text colour, for no colour and [neutralRoleIndex].
Color? roleNameColor(RoleColour colour, List<Color> grounds) {
  if (chosenRoleIndex(colour) == neutralRoleIndex) return null;
  final chosen = chosenRoleColor(colour);
  return chosen == null
      ? null
      : mixForContrast(chosen, grounds, minRatio: _nameTextRatio);
}

/// The colours a name can wear, the highest role first. Somebody copied from
/// another server holds no role here and wears those they had there.
Iterable<RoleColour> _nameColors(api.UserProfile member) sync* {
  for (var at = 0; at < member.roleColors.length; at++) {
    yield member.roleColourAt(at);
  }
  yield* member.copiedRoles.map((role) => role.colour);
}

/// [member]'s name colour on [grounds]: their highest role with a chosen
/// colour, as [roleNameColor] draws it; a neutral one ends the search.
Color? memberNameColor(api.UserProfile? member, List<Color> grounds) {
  if (member == null) return null;
  for (final colour in _nameColors(member)) {
    if (chosenRoleColor(colour) != null) return roleNameColor(colour, grounds);
  }
  return null;
}

/// An offline row's name on [grounds], the first being the one at rest:
/// [neutral] at the row's offline opacity, and a [roleColour] at that opacity
/// over it, so the colour greys out rather than only darkening; each moved
/// back just far enough to stay AA.
Color offlineNameColor(
  Color? roleColour, {
  required Color neutral,
  required List<Color> grounds,
}) {
  Color dim(Color colour, Color under) => mixForContrast(
    Color.alphaBlend(colour.withValues(alpha: AppListRow.mutedOpacity), under),
    grounds,
    minRatio: _nameTextRatio,
  );
  final grey = dim(neutral, grounds.first);
  return roleColour == null ? grey : dim(roleColour, grey);
}
