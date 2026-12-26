// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Trying a theme on the whole app before using it. Nothing is stored, so
/// closing the app while trying keeps the old theme.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'theme_slot.dart';

class ThemeTrial {
  const ThemeTrial(this.themes, this.index);

  /// The page's themes in its order.
  final List<ThemeSlot> themes;
  final int index;

  ThemeSlot get current => themes[index];
}

class ThemeTrialController extends Notifier<ThemeTrial?> {
  @override
  ThemeTrial? build() => null;

  /// Starts on [first], or on the first theme when it is not among [themes].
  void start(List<ThemeSlot> themes, ThemeSlot first) {
    if (themes.isEmpty) return;
    final at = themes.indexWhere((t) => t.source == first.source);
    state = ThemeTrial(themes, at < 0 ? 0 : at);
  }

  /// Steps [by] themes, round the ends.
  void step(int by) {
    final now = state;
    if (now == null) return;
    state = ThemeTrial(now.themes, (now.index + by) % now.themes.length);
  }

  /// Ends the trial and answers the theme that was being tried.
  ThemeSlot? end() {
    final tried = state?.current;
    state = null;
    return tried;
  }
}

final themeTrialProvider = NotifierProvider<ThemeTrialController, ThemeTrial?>(
  ThemeTrialController.new,
);
