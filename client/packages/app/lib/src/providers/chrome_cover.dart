// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether something in the app chrome, drawn above the Navigator, must be
/// seen and answered: a locked app, a ringing call, a call-audio question, or
/// the title bar's open menu. A
/// native view floats over all Flutter drawing, so a page showing one has to
/// step aside while this is true. Toasts and pills are left out on purpose:
/// they are glances, and hiding a game for each would blank it constantly.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/auth/providers/client_floor.dart';
import '../features/auth/providers/server_identity_recheck.dart';
import '../features/voice/providers/call_audio_ask.dart';
import '../features/voice/providers/dm_call_ring_controller.dart';
import '../features/voice/providers/picture_in_picture.dart';
import 'app_lock_controller.dart';

/// How many mounted `CoversPage` surfaces float over the page right now.
final pageCoversProvider = StateProvider<int>((ref) => 0);

/// Whether a gate below the app chrome has taken over the screen: a client the server refuses, a server whose key changed, a feed shown full window.
final gateCoversPageProvider = Provider<bool>(
  (ref) =>
      ref.watch(clientFloorProvider).valueOrNull == ClientFloor.tooOld ||
      ref.watch(serverIdentityChangeProvider).valueOrNull != null ||
      ref.watch(pictureInPictureFeedProvider) != null,
);

/// Whether the app itself is out of reach: locked, or behind one of those gates.
final appShutProvider = Provider<bool>(
  (ref) =>
      ref.watch(gateCoversPageProvider) || ref.watch(appLockControllerProvider),
);

final appChromeCoversPageProvider = Provider<bool>(
  (ref) =>
      ref.watch(appShutProvider) ||
      ref.watch(
            dmCallRingControllerProvider.select((s) => s.visibleIncoming),
          ) !=
          null ||
      ref.watch(pendingCallAudioAskProvider) != null ||
      ref.watch(pageCoversProvider) > 0,
);
