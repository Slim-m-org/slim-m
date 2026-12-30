// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// App state a search entry can depend on, so settings search never offers a
/// row the pane is not rendering.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../spotify/spotify_config.dart';
import '../../../spotify/spotify_link.dart';
import '../../../spotify/spotify_link_status.dart';
import '../../voice/providers/call_stats.dart';
import 'connections_offered.dart';
import 'linked_accounts.dart';
import 'listener_offered.dart';
import 'settings_index.dart';
import 'theme_selection.dart';

enum SettingsGate {
  spotifyConfigured,
  spotifyLinked,
  steamLinked,
  spaceDefaultTheme,

  /// The Connections page lists accounts to link, or linked ones.
  linkedAccounts,

  /// The Connections page has a Discord row.
  discordLink,

  /// The Connections page has a Slack row.
  slackLink,

  /// There is an old account to claim, or a request of the caller's own.
  claim,

  /// The Space transcribes calls, so there are stats to show.
  callTranscripts,

  /// The account may change Space settings, not only read a pane.
  manageServer,

  /// Left out where no listener can be had, see [listenerLeftOutProvider].
  callListener,
}

bool _open(Ref ref, SettingsGate gate) => switch (gate) {
  SettingsGate.spotifyConfigured => _spotifyConfigured(ref),
  SettingsGate.spotifyLinked =>
    _spotifyConfigured(ref) &&
        ref.watch(spotifyLinkStatusProvider) is SpotifyConnected,
  SettingsGate.steamLinked =>
    ref.watch(myLinkedAccountsProvider).valueOrNull?.any((l) => l.isSteam) ??
        false,
  SettingsGate.spaceDefaultTheme => ref.watch(spaceDefaultSlotProvider) != null,
  SettingsGate.linkedAccounts => ref.watch(
    connectionsOfferedProvider.select((offered) => offered.accounts),
  ),
  SettingsGate.discordLink => ref.watch(
    connectionsOfferedProvider.select((offered) => offered.discord),
  ),
  SettingsGate.slackLink => ref.watch(
    connectionsOfferedProvider.select((offered) => offered.slack),
  ),
  SettingsGate.claim => ref.watch(
    connectionsOfferedProvider.select((offered) => offered.claim),
  ),
  SettingsGate.callTranscripts => ref.watch(callStatsAvailableProvider),
  SettingsGate.manageServer =>
    ref.watch(myPermissionsProvider) & Perm.manageServer != 0,
  SettingsGate.callListener => !ref.watch(listenerLeftOutProvider),
};

bool _spotifyConfigured(Ref ref) =>
    ref.watch(spotifyClientIdProvider.select((id) => id.isNotEmpty));

/// [personalSettingsIndex] minus what this build and account cannot show.
final personalSearchEntriesProvider = Provider<List<SettingsEntry>>(
  (ref) => _offered(ref, personalSettingsIndex),
);

/// [spaceSettingsIndex] minus what this Space cannot show.
final spaceSearchEntriesProvider = Provider.autoDispose<List<SettingsEntry>>(
  (ref) => _offered(ref, spaceSettingsIndex),
);

List<SettingsEntry> _offered(Ref ref, List<SettingsEntry> index) {
  final entries = <SettingsEntry>[];
  for (final entry in index) {
    final gate = entry.gate;
    if (gate != null && !_open(ref, gate)) continue;
    final keywordGate = entry.keywordGate;
    final extra = keywordGate == null || _open(ref, keywordGate);
    entries.add(extra ? entry.withKeywords(entry.gatedKeywords) : entry);
  }
  return entries;
}
