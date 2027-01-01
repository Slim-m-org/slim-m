// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A move with the bot of whoever hosts this Space, which goes on on a page of
/// theirs. What stands here and there about it is the same.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../external_link.dart';

/// Opens the host's page; replaced in tests.
final hostPageOpenerProvider = Provider<Future<bool> Function(Uri page)>(
  (ref) => openPageThatLeadsBack,
);

/// How long the host is asked whether its bot has left, once a copy is over.
const _leavesWithin = Duration(minutes: 10);

extension HostMoveWords on DiscordHostMove {
  String get serverName => switch (server) {
    final name? when name.isNotEmpty => name,
    _ => 'your Discord server',
  };

  /// A server is still to be brought here, or brought once more.
  bool get isToBring => switch (state) {
    DiscordHostMoveState.none ||
    DiscordHostMoveState.chosen ||
    DiscordHostMoveState.stopped => true,
    _ => false,
  };

  /// Something from Discord is on its way, so the Space gets its name and its
  /// ways from there.
  bool get isExpected => switch (state) {
    DiscordHostMoveState.none ||
    DiscordHostMoveState.chosen ||
    DiscordHostMoveState.copying ||
    DiscordHostMoveState.paused => true,
    _ => false,
  };

  /// What the owner has to put right at Discord before the copy goes on.
  ({String words, String button})? get repair => switch (trouble) {
    _
        when state != DiscordHostMoveState.copying &&
            state != DiscordHostMoveState.paused =>
      null,
    DiscordHostMove.botGone => (
      words:
          'The bot is no longer in $serverName. Add it again to continue the '
          'copy.',
      button: 'Add it again',
    ),
    DiscordHostMove.noRights => (
      words:
          'The bot can no longer read $serverName. Give its role View '
          'Channels and Read Message History to continue.',
      button: 'See the copy',
    ),
    _ => null,
  };

  /// Why a copy ended early, if it was for a reason at Discord.
  String? get ending => trouble == DiscordHostMove.ownerChanged
      ? '$serverName has a new owner on Discord now, so the copy has stopped.'
      : null;

  /// The next step, as a row says it; null when it is not for the owner to do.
  String? get nextStep => switch (state) {
    _ when trouble == DiscordHostMove.botGone && repair != null =>
      'Add the bot to $serverName again',
    _ when repair != null => 'Let the bot read $serverName',
    DiscordHostMoveState.none => 'Bring your Discord server',
    DiscordHostMoveState.chosen => 'Bring $serverName',
    DiscordHostMoveState.stopped => 'Copy your Discord server again',
    _ => null,
  };
}

/// Whether the host's bot still has to leave, which nobody tells this server.
bool botIsLeaving(DiscordImportOverview overview, {DateTime? now}) {
  final import = overview.import;
  final host = overview.hostMove;
  final ended = import?.finishedAt;
  if (import == null || host == null || ended == null) return false;
  if (!import.botOfHost || !import.state.isOver) return false;
  final since = (now ?? DateTime.now()).millisecondsSinceEpoch - ended;
  return host.botLeftAt == null && since < _leavesWithin.inMilliseconds;
}
