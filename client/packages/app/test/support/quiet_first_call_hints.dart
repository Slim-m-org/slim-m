// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first-call hints take a row above the dock, so a fixture that measures the dock marks them seen.
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/call_dock_hint.dart'
    show micCueSeenKey, shareHintSeenKey;

/// Seeds fresh preferences with both hints seen, unless [keep] is true.
void quietFirstCallHints(bool keep) {
  if (keep) return;
  SharedPreferences.setMockInitialValues({
    shareHintSeenKey: true,
    micCueSeenKey: '',
  });
}

/// Marks both hints seen on top of whatever the test already seeded, unless [keep] is true.
Future<void> quietFirstCallHintsKeepingPrefs(bool keep) async {
  if (keep) return;
  final prefs = await SharedPreferences.getInstance();
  if (!prefs.containsKey(shareHintSeenKey)) {
    await prefs.setBool(shareHintSeenKey, true);
  }
  if (!prefs.containsKey(micCueSeenKey)) {
    await prefs.setString(micCueSeenKey, '');
  }
}
