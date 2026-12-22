// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one web app (decision 0149) that is running right now, which outlives
/// the page it was started from: full size on the /play route, or a small
/// window over the app.
library;

import 'package:flutter/widgets.dart' show Route;
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/chrome_cover.dart';
import '../../../providers/overlay_cover.dart';
import '../../../providers/providers.dart';
import '../../accounts/providers/account_providers.dart';
import '../../auth/providers/server_identity_recheck.dart';

enum GameSize { full, small }

class RunningGame {
  const RunningGame({
    required this.channelId,
    required this.moduleId,
    required this.size,
  });

  final String channelId;
  final String moduleId;
  final GameSize size;

  bool isGame(String channelId, String moduleId) =>
      this.channelId == channelId && this.moduleId == moduleId;

  RunningGame withSize(GameSize next) =>
      RunningGame(channelId: channelId, moduleId: moduleId, size: next);
}

class RunningGameController extends Notifier<RunningGame?> {
  bool _alive = true;

  /// Whether the running page is showing the game, which only the page knows; a page that never started cannot be kept.
  bool live = false;

  /// False once the account's container is gone, when nothing may be asked of it.
  bool get alive => _alive;

  @override
  RunningGame? build() {
    ref.onDispose(() => _alive = false);
    // A game belongs to one signed-in session on one server.
    final session = ref.read(sessionProvider);
    var player = session.tokens?.userId;
    final ended = session.changes.listen((tokens) {
      if (tokens?.userId == player) return;
      player = tokens?.userId;
      leave();
    });
    ref.onDispose(ended.cancel);
    // An account that is not on screen keeps no game running, and none restarts when it comes back.
    final host = ref.read(accountHostProvider);
    if (host != null) {
      final container = ref.container;
      void checkActive() {
        if (!identical(host.active?.container, container)) leave();
      }

      host.addListener(checkActive);
      ref.onDispose(() => host.removeListener(checkActive));
    }
    ref.listen(serverUrlProvider, (_, _) => leave());
    ref.listen(serverIdentityChangeProvider, (_, next) {
      if (next.valueOrNull != null) leave();
    });
    return null;
  }

  /// Starts this game full size, or brings it back if it is the one running.
  void enter(String channelId, String moduleId) {
    final running = state;
    if (running != null && running.isGame(channelId, moduleId)) {
      state = running.withSize(GameSize.full);
      return;
    }
    live = false;
    state = RunningGame(
      channelId: channelId,
      moduleId: moduleId,
      size: GameSize.full,
    );
  }

  void minimise() {
    final running = state;
    if (running != null) state = running.withSize(GameSize.small);
  }

  void leave() {
    if (!_alive) return;
    live = false;
    state = null;
  }
}

final runningGameProvider =
    NotifierProvider<RunningGameController, RunningGame?>(
      RunningGameController.new,
    );

/// Where the player left the small window, for the rest of the session; null until it is moved.
final gameWindowRectProvider = StateProvider<Rect?>((ref) => null);

/// How much room the slim bar takes above the composer; 0 while it is not shown.
const double gameBarReserve = 60;

final gameBarReserveProvider = StateProvider<double>((ref) => 0);

/// The overlays that were already up when the /play route opened; they lie under it, not over it.
final gameOverlaysBelowProvider = StateProvider<Set<Route<dynamic>>>(
  (ref) => const {},
);

/// A sheet, dialog or menu is up over the game, which sits above the navigator and must step aside for it.
final gameCoveredProvider = Provider<bool>((ref) {
  final full = ref.watch(
    runningGameProvider.select((game) => game?.size == GameSize.full),
  );
  final stack = ref.watch(overlayCoverProvider);
  final overlay = full
      ? stack.hasAbove(ref.watch(gameOverlaysBelowProvider))
      : stack.covers(null);
  return overlay ||
      ref.watch(pageCoversProvider) > 0 ||
      ref.watch(gateCoversPageProvider);
});
