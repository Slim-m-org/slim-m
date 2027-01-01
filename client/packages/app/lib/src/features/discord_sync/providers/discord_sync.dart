// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How this Space keeps up with a Discord server: where it stands, asked again
/// while that changes by itself, and what the settings do to it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../../move_server/providers/move_server.dart'
    show moveServerPollIntervalProvider;
import '../../move_server/providers/move_server_news.dart';

/// Null from a server that cannot do it.
final discordSyncProvider = FutureProvider.autoDispose<DiscordLinkStatus?>((
  ref,
) async {
  Timer? timer;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    timer?.cancel();
  });
  void askAgain(DiscordLink? link) {
    final pause = switch (link) {
      _ when disposed => null,
      DiscordLink(state: DiscordLinkState.waiting || DiscordLinkState.ready) ||
      DiscordLink(isEnding: true) ||
      DiscordLink(
        state: DiscordLinkState.running,
        isLive: false,
      ) => moveServerPollIntervalProvider,
      DiscordLink(state: DiscordLinkState.running) =>
        moveServerNewsIntervalProvider,
      _ => null,
    };
    if (pause != null) timer = Timer(ref.read(pause), ref.invalidateSelf);
  }

  final last = ref.state.valueOrNull;
  try {
    final status = await ref.watch(apiProvider).getDiscordLink();
    askAgain(status.link);
    return status;
  } on NotFoundException {
    return null;
  } on ApiException {
    askAgain(last?.link);
    rethrow;
  }
});

/// While it goes on its bot must keep the token it has.
final discordSyncGoesOnProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    discordSyncProvider.select((asked) => _goesOn(asked.valueOrNull?.link)),
  ),
);

bool _goesOn(DiscordLink? link) =>
    link != null && link.state != DiscordLinkState.ended;

/// Whether [discordSyncProvider] has something for the viewer: the owner can
/// begin it once a Discord server was copied, administrators see one going on.
final discordSyncShownProvider = Provider.autoDispose<bool>((ref) {
  final isOwner = ref.watch(roleLadderProvider.select((l) => l.isOwner));
  final hasCopy =
      isOwner &&
      ref.watch(
        latestImportOverviewProvider.select(
          (asked) => asked.valueOrNull?.copied?.origin == ImportOrigin.discord,
        ),
      );
  final isAdmin =
      isOwner ||
      ref.watch(myPermissionsProvider).hasPermission(Perm.administrator);
  if (!isAdmin) return false;
  return ref.watch(
    discordSyncProvider.select(
      (asked) =>
          _goesOn(asked.valueOrNull?.link) ||
          hasCopy && asked.valueOrNull != null,
    ),
  );
});

/// The writes; each leaves [discordSyncProvider] to be asked again.
class DiscordSyncActions {
  const DiscordSyncActions(this._ref);

  final Ref _ref;

  Future<void> _then(Future<void> Function(SlimmApi api) write) async {
    try {
      await write(_ref.read(apiProvider));
    } finally {
      _ref.invalidate(discordSyncProvider);
    }
  }

  /// [token] is null where the host brings the bot.
  Future<void> begin([String? token]) =>
      _then((api) => api.beginDiscordLink(token));

  Future<void> askAgain() => _then((api) => api.renewDiscordLinkCode());

  Future<void> run() => _then((api) => api.runDiscordLink());

  Future<void> pause() => _then((api) => api.pauseDiscordLink());

  Future<void> stop({DiscordLinkHeld? held}) =>
      _then((api) => api.stopDiscordLink(held: held));

  Future<void> decideDeletes(
    DiscordLinkHeld held, {
    required bool fromDiscord,
  }) => _then(
    (api) => api.decideDiscordLinkDeletes(held, fromDiscord: fromDiscord),
  );

  Future<void> setMode(String channelId, DiscordLinkMode mode) =>
      _then((api) => api.setDiscordLinkChannel(channelId, mode));
}

final discordSyncActionsProvider = Provider<DiscordSyncActions>(
  DiscordSyncActions.new,
);
