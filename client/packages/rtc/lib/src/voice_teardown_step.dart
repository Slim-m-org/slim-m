// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The guard every call-ending step runs inside.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Runs one teardown step, absorbing its failure so it cannot abandon the
/// steps after it.
///
/// Hanging up has to reach the room disconnect whatever a platform said about
/// a broadcast it was already asked to stop, and has to reach the room
/// dispose whatever the disconnect said - a room already gone is the state
/// this wanted anyway. Before this, only `disconnect` was guarded, so a throw
/// from either step ahead of it left the room connected,
/// [VoiceCallFlow.leave] throwing rather than settling, and whatever the
/// caller resets on a hang-up unreached - which reads on screen as a hang-up
/// that did nothing.
///
/// Deliberately does not record the failure as the session's last error: that
/// field is what a join, camera or share failure turns into visible copy, and
/// a teardown has no caller left that could act on one.
Future<void> teardownStep(Future<void> Function() run) async {
  try {
    await run();
  } catch (error, stack) {
    AppLog.swallowed(LogTag.voice,
        'A call cleanup step failed; carrying on with the rest', error, stack);
    // See this function's own doc comment for why nothing is kept.
  }
}
