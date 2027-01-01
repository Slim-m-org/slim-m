// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a move with the bot of whoever hosts the Space stands on their page.
library;

/// Where a move with the host's bot is, as the host's page has it.
enum DiscordHostMoveState {
  /// The owner said that they come from Discord, and has chosen no server yet.
  none,

  /// A server is chosen, and its copy has not begun.
  chosen,
  copying,
  paused,
  done,
  stopped,

  /// A word this version does not know, about which nothing is shown.
  unknown,
}

/// The move into this Space with the bot of whoever hosts it.
class DiscordHostMove {
  const DiscordHostMove({
    required this.state,
    this.page,
    this.server,
    this.percent,
    this.trouble,
    this.botLeftAt,
    this.botName,
  });

  /// The bot is not in the server any more.
  static const botGone = 'bot_gone';

  /// The bot may not read there.
  static const noRights = 'no_rights';

  /// The server got another owner, which ended the copy.
  static const ownerChanged = 'owner_changed';

  final DiscordHostMoveState state;

  /// The host's page where the owner goes on; null where the app does it all.
  final String? page;

  /// The name of the server that was chosen.
  final String? server;

  /// How much of messages and files together is here, 0 to 100.
  final int? percent;

  /// Why nothing moves, or why it ended early.
  final String? trouble;

  /// When Discord confirmed that the bot is out of the server.
  final int? botLeftAt;

  /// What the bot is called at Discord.
  final String? botName;

  factory DiscordHostMove.fromJson(Map<String, dynamic> json) =>
      DiscordHostMove(
        state: DiscordHostMoveState.values.asNameMap()[json['state']] ??
            DiscordHostMoveState.unknown,
        page: json['page'] as String?,
        server: json['server'] as String?,
        percent: json['percent'] as int?,
        trouble: json['trouble'] as String?,
        botLeftAt: json['bot_left_at'] as int?,
        botName: json['bot_name'] as String?,
      );
}
