// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which theme the app wears: the choice, the Space default over it while it
/// is followed, and a theme being tried over both.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_trial.dart';

/// The colours of both kinds, and which decides.
typedef WornTokens = ({AppTokens light, AppTokens dark, ThemeMode mode});

class WornTheme {
  const WornTheme({
    required this.light,
    required this.dark,
    required this.mode,
    this.followed,
  });

  final ThemeSlot light;
  final ThemeSlot dark;
  final ThemeMode mode;

  /// The Space default, while it decides.
  final ThemeSlot? followed;

  ThemeSlot slot(Brightness kind) => kind == Brightness.light ? light : dark;

  /// The one on screen; [device] only matters while the system decides.
  ThemeSlot showing(Brightness device) => slot(switch (mode) {
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
    ThemeMode.system => device,
  });

  WornTheme _only(ThemeSlot slot, {ThemeSlot? followed}) => WornTheme(
    light: slot.brightness == Brightness.light ? slot : light,
    dark: slot.brightness == Brightness.dark ? slot : dark,
    mode: themeModeOf(slot.brightness),
    followed: followed,
  );
}

/// The theme somebody chose, whatever is being tried.
final chosenThemeProvider = Provider<WornTheme>((ref) {
  final chosen = ref.watch(themeSelectionProvider);
  final own = WornTheme(
    light: chosen.light,
    dark: chosen.dark,
    mode: chosen.mode,
  );
  final spaceDefault = chosen.following
      ? ref.watch(spaceDefaultSlotProvider)
      : null;
  return spaceDefault == null
      ? own
      : own._only(spaceDefault, followed: spaceDefault);
});

/// The theme on screen.
final wornThemeProvider = Provider<WornTheme>((ref) {
  final chosen = ref.watch(chosenThemeProvider);
  final tried = ref.watch(themeTrialProvider.select((t) => t?.current));
  return tried == null ? chosen : chosen._only(tried);
});
