// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether closing the desktop window keeps the app running in the tray, as
/// a user setting. On by default, like Discord; off makes the close button
/// quit, for people who read a window that will not close as a bug.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/preference_controller.dart';

const closeToTrayKey = 'slimm.desktop.close_to_tray';

class CloseToTrayController extends BoolPreferenceController {
  CloseToTrayController() : super(storageKey: closeToTrayKey, fallback: true);
}

final closeToTrayProvider = NotifierProvider<CloseToTrayController, bool>(
  CloseToTrayController.new,
);
