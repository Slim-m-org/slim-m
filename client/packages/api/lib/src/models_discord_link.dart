// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeping up with a copied Discord server: its messages come here, and only
/// replies to them go back.
library;

/// How a reply that was also meant for Discord stands there.
enum DiscordReply {
  waiting,
  sent,
  refused;

  static DiscordReply? parse(Object? wire) => values.asNameMap()[wire];
}

/// Where a link is. An unknown state reads as [ended], which offers a new one.
enum DiscordLinkState {
  /// For the owner of the Discord server to agree.
  waiting,
  ready,
  running,
  paused,
  ended,
}

/// How a channel keeps up. The server knows more ways, which no screen offers.
enum DiscordLinkMode {
  replies('replies'),
  fromDiscord('in'),
  off('off');

  const DiscordLinkMode(this.wire);

  final String wire;

  static DiscordLinkMode? parse(Object? wire) {
    for (final mode in values) {
      if (mode.wire == wire) return mode;
    }
    return null;
  }
}

/// What becomes of deletes that were held back when a link ends.
enum DiscordLinkHeld {
  carryOut('carry_out'),

  /// The messages stay where they still are.
  drop('drop');

  const DiscordLinkHeld(this.wire);

  final String wire;
}

class DiscordLinkChannel {
  const DiscordLinkChannel({required this.channelId, this.mode, this.problem});

  factory DiscordLinkChannel.fromJson(Map<String, dynamic> json) =>
      DiscordLinkChannel(
        channelId: json['channel_id'] as String,
        mode: DiscordLinkMode.parse(json['mode']),
        problem: json['problem'] as String?,
      );

  final String channelId;

  /// Null for a way this app does not know.
  final DiscordLinkMode? mode;

  /// What went wrong last, such as a right the bot lacks.
  final String? problem;
}

/// What `GET /discord-link` answers: every member learns whether they can
/// reply there, and administrators see the link.
class DiscordLinkStatus {
  const DiscordLinkStatus({
    this.canReply = false,
    this.isHosted = false,
    this.link,
  });

  factory DiscordLinkStatus.fromJson(Map<String, dynamic> json) =>
      DiscordLinkStatus(
        canReply: json['can_reply'] as bool? ?? false,
        isHosted: json['is_hosted'] as bool? ?? false,
        link: switch (json['link']) {
          final Map<String, dynamic> link => DiscordLink.fromJson(link),
          _ => null,
        },
      );

  /// The caller linked a Discord account, and it may write on that server.
  final bool canReply;

  /// The host of this Space brings the bot, so nobody here needs a token.
  final bool isHosted;
  final DiscordLink? link;
}

/// The page where the owner of the Discord server agrees, for a hosted Space.
class DiscordLinkAsk {
  const DiscordLinkAsk({required this.url, required this.until});

  static DiscordLinkAsk? parse(Object? json) => switch (json) {
        {'url': final String url, 'until': final int until} =>
          DiscordLinkAsk(url: url, until: until),
        _ => null,
      };

  final String url;

  /// When the page stops working, in Unix milliseconds.
  final int until;
}

class DiscordLink {
  const DiscordLink({
    required this.state,
    this.botName = '',
    this.space = '',
    this.isSpaceConfirmed = false,
    this.isLive = false,
    this.isReachable = true,
    this.catchingUp = 0,
    this.lastMessageAt,
    this.heldFromDiscord = 0,
    this.heldToDiscord = 0,
    this.undone = 0,
    this.isEnding = false,
    this.channels = const [],
    this.guildName,
    this.code,
    this.codeSecondsLeft,
    this.inviteUrl,
    this.ask,
    this.problem,
  });

  factory DiscordLink.fromJson(Map<String, dynamic> json) {
    int count(String key) => json[key] as int? ?? 0;
    return DiscordLink(
      state: DiscordLinkState.values.asNameMap()[json['state']] ??
          DiscordLinkState.ended,
      botName: json['bot_name'] as String? ?? '',
      space: json['space'] as String? ?? '',
      isSpaceConfirmed: json['space_confirmed'] as bool? ?? false,
      isLive: json['live'] as bool? ?? false,
      isReachable: json['reachable'] as bool? ?? true,
      catchingUp: count('catching_up'),
      lastMessageAt: json['last_message_at'] as int?,
      heldFromDiscord: count('held_from_discord'),
      heldToDiscord: count('held_to_discord'),
      undone: count('undone_from_discord') + count('undone_to_discord'),
      isEnding: json['ending'] as bool? ?? false,
      channels: [
        for (final channel in json['channels'] as List<dynamic>? ?? const [])
          DiscordLinkChannel.fromJson(channel as Map<String, dynamic>),
      ],
      guildName: json['guild_name'] as String?,
      code: json['code'] as String?,
      codeSecondsLeft: json['code_seconds_left'] as int?,
      inviteUrl: json['invite_url'] as String?,
      ask: DiscordLinkAsk.parse(json['ask']),
      problem: json['problem'] as String?,
    );
  }

  final DiscordLinkState state;
  final String botName;

  /// The address the owner of the Discord server sees as the other side.
  final String space;

  /// Whether whoever runs this Space's server has set that address.
  final bool isSpaceConfirmed;

  /// Everything that was missed is read, and new messages come at once.
  final bool isLive;

  /// False while Discord does not answer.
  final bool isReachable;

  /// How many channels and threads are still to be read; how many messages that is Discord does not say.
  final int catchingUp;
  final int? lastMessageAt;

  /// Deletes that wait for an administrator because there were suddenly many.
  final int heldFromDiscord;
  final int heldToDiscord;

  /// Those, and the ones that only wait for Discord; all of them would be lost
  /// if the link ended now.
  final int undone;

  /// Only what must still be taken back is done, and then the link is over.
  final bool isEnding;
  final List<DiscordLinkChannel> channels;
  final String? guildName;

  /// What the owner of the server types on Discord while [state] is waiting.
  final String? code;
  final int? codeSecondsLeft;

  /// Where the bot is added to the server; the host's bot needs none here.
  final String? inviteUrl;

  /// In place of [code] in a hosted Space.
  final DiscordLinkAsk? ask;
  final String? problem;

  /// Whether ending it needs a [DiscordLinkHeld].
  bool get needsHeldChoice => undone > 0;
}
