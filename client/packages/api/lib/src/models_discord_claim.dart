// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// What a server that hands out claim codes names in `Version.capabilities`.
const String discordClaimCodes = 'discord_claim_codes';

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
