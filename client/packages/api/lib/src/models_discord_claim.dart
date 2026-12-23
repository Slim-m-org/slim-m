// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// What a server that hands out claim codes names in `Version.capabilities`.
const String discordClaimCodes = 'discord_claim_codes';

/// The account a code is for, to be looked at before it is claimed for good.
class DiscordClaimPreview {
  const DiscordClaimPreview({
    required this.userId,
    required this.displayName,
    required this.messages,
    this.avatarUpdatedAt,
  });

  final String userId;
  final String displayName;
  final int messages;

  /// As on [UserProfile]; null without a picture.
  final int? avatarUpdatedAt;

  factory DiscordClaimPreview.fromJson(Map<String, dynamic> json) =>
      DiscordClaimPreview(
        userId: json['user_id'] as String,
        displayName: json['display_name'] as String,
        messages: json['messages'] as int? ?? 0,
        avatarUpdatedAt: json['avatar_updated_at'] as int?,
      );
}

/// What somebody got by claiming an account copied from Discord.
class DiscordClaim {
  const DiscordClaim({
    required this.displayName,
    required this.messages,
    this.heldBack = const [],
  });

  /// The name the account had here.
  final String displayName;
  final int messages;

  /// Names of roles an administrator still has to give.
  final List<String> heldBack;

  factory DiscordClaim.fromJson(Map<String, dynamic> json) => DiscordClaim(
        displayName: json['display_name'] as String,
        messages: json['messages'] as int? ?? 0,
        heldBack: (json['held_back'] as List?)?.cast<String>() ?? const [],
      );
}
