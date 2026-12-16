// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether something in the app chrome, drawn above the Navigator, must be
/// seen and answered: a locked app, a ringing call, a call-audio question, or
/// the title bar's open menu. A
/// native view floats over all Flutter drawing, so a page showing one has to
/// step aside while this is true. Toasts and pills are left out on purpose:
/// they are glances, and hiding a game for each would blank it constantly.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/voice/providers/call_audio_ask.dart';
import '../features/voice/providers/dm_call_ring_controller.dart';
import 'app_lock_controller.dart';

/// How many mounted `CoversPage` surfaces float over the page right now.
final pageCoversProvider = StateProvider<int>((ref) => 0);

final appChromeCoversPageProvider = Provider<bool>(
  (ref) =>
      ref.watch(appLockControllerProvider) ||
      ref.watch(
            dmCallRingControllerProvider.select((s) => s.visibleIncoming),
          ) !=
          null ||
      ref.watch(pendingCallAudioAskProvider) != null ||
      ref.watch(pageCoversProvider) > 0,
);
