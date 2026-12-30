// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether this install may update itself on launch.
///
/// On unless the person turned it off (decision 0025, addendum 2026-09-29):
/// nothing asks at signup or at the splash, and Settings under About is the
/// one place the choice is made. An absent key means the default, and a saved
/// answer of either kind is always kept.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'preference_controller.dart';

const autoUpdateKey = 'slimm.updates.automatic';

/// The stored answer, or on when nothing was ever saved. Read directly (not
/// through the provider) by the splash, which runs before the widget tree
/// exists.
bool loadAutoUpdatePreference(SharedPreferences prefs) =>
    prefs.getBool(autoUpdateKey) ?? true;

class AutoUpdateController extends BoolPreferenceController {
  AutoUpdateController() : super(storageKey: autoUpdateKey, fallback: true);
}

final autoUpdateProvider = NotifierProvider<AutoUpdateController, bool>(
  AutoUpdateController.new,
);
