// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What there is to link on this server, so that the Connections page is only
/// listed where it has something on it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/server_info.dart';
import '../../../spotify/spotify_config.dart';
import '../../members/providers/activity_feeds.dart';
import '../../move_server/providers/claim_requests.dart';
import 'linked_accounts.dart';

class ConnectionsOffered {
  const ConnectionsOffered({
    required this.discord,
    required this.slack,
    required this.steam,
    required this.spotify,
    required this.claim,
    required this.listening,
  });

  final bool discord;
  final bool slack;
  final bool steam;
  final bool spotify;

  /// Taking over an account copied from elsewhere without linking one.
  final bool claim;

  /// This device has a media player to share the track of.
  final bool listening;

  bool get accounts => discord || slack || steam || spotify;
  bool get any => accounts || claim || listening;

  @override
  bool operator ==(Object other) =>
      other is ConnectionsOffered &&
      other.discord == discord &&
      other.slack == slack &&
      other.steam == steam &&
      other.spotify == spotify &&
      other.claim == claim &&
      other.listening == listening;

  @override
  int get hashCode =>
      Object.hash(discord, slack, steam, spotify, claim, listening);
}

/// An account that is linked already stays listed, to be unlinked. Discord and
/// Slack are offered only where there is something to claim with them.
final connectionsOfferedProvider = Provider.autoDispose<ConnectionsOffered>((
  ref,
) {
  final server = ref.watch(serverInfoProvider).valueOrNull;
  final links = ref.watch(myLinkedAccountsProvider).valueOrNull ?? const [];
  final openings = ref.watch(claimOpeningsProvider);
  return ConnectionsOffered(
    discord:
        links.any((link) => link.isDiscord) ||
        server?.discordLinkEnabled != false &&
            openings.allows(api.ImportOrigin.discord) &&
            !ref.watch(discordLinkUnavailableProvider),
    slack:
        links.any((link) => link.isSlack) ||
        server?.slackLinkEnabled == true &&
            openings.allows(api.ImportOrigin.slack) &&
            !ref.watch(slackLinkUnavailableProvider),
    steam:
        links.any((link) => link.isSteam) ||
        server?.steamLinkEnabled == true &&
            !ref.watch(steamLinkUnavailableProvider),
    spotify: ref.watch(spotifyClientIdProvider).isNotEmpty,
    claim: openings.isOffered,
    listening: ref.watch(nowPlayingSourceProvider) != null,
  );
});
