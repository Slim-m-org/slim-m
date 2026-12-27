// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An account a member linked from elsewhere (`LinkedAccount` in the schema).
library;

/// Who a member is on another service. Discord, Slack and Steam.
class LinkedAccount {
  const LinkedAccount({
    required this.provider,
    required this.username,
    required this.linkedAt,
    this.displayName,
    this.workspace,
    this.avatarUpdatedAt,
    this.shareActivity = false,
  });

  factory LinkedAccount.fromJson(Map<String, dynamic> json) => LinkedAccount(
        provider: json['provider'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String?,
        workspace: json['workspace'] as String?,
        linkedAt: json['linked_at'] as int,
        avatarUpdatedAt: json['avatar_updated_at'] as int?,
        shareActivity: json['share_activity'] as bool? ?? false,
      );

  final String provider;

  /// For Slack the id of the person there; their name is [displayName].
  final String username;

  /// Null when the service told no name.
  final String? displayName;

  /// The Slack workspace's name, in the member's own list only; null for other
  /// services and older links.
  final String? workspace;
  final int linkedAt;

  /// Null when the server stored no picture; also the cache key for one.
  final int? avatarUpdatedAt;

  /// Whether the member shows the game they play (Steam only).
  final bool shareActivity;

  bool get isSteam => provider == LinkedAccount.steam;

  bool get isDiscord => provider == LinkedAccount.discord;

  bool get isSlack => provider == LinkedAccount.slack;

  static const discord = 'discord';
  static const slack = 'slack';
  static const steam = 'steam';
}

/// Where the browser goes to link an account, and for how long that visit holds.
class LinkStart {
  const LinkStart({required this.url, this.lifetime});

  factory LinkStart.fromJson(Map<String, dynamic> json) => LinkStart(
        url: json['url'] as String,
        lifetime: switch (json['expires_in_seconds']) {
          final int seconds => Duration(seconds: seconds),
          _ => null,
        },
      );

  final String url;

  /// Null from a server that does not say.
  final Duration? lifetime;
}
