// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// App state a search entry can depend on, so settings search never offers a
/// row the pane is not rendering.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../spotify/spotify_config.dart';
import '../../../spotify/spotify_link.dart';
import '../../../spotify/spotify_link_status.dart';
import '../../discord_sync/providers/discord_sync.dart';
import '../../host/providers/host.dart';
import '../../move_server/providers/move_server_news.dart'
    show hasImportProvider;
import '../../voice/providers/call_stats.dart';
import 'connections_offered.dart';
import 'linked_accounts.dart';
import 'listener_offered.dart';
import 'settings_index.dart';
import 'space_settings_access.dart';
import 'theme_selection.dart';

enum SettingsGate {
  spotifyConfigured,
  spotifyLinked,
  steamLinked,

  /// This device has a media player to share the track of.
  listening,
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

  /// Reset codes and claims of old messages are an administrator's.
  administrator,

  /// Only the owner brings a server in.
  owner,

  /// The owner did bring one in.
  hasImport,

  /// The owner has no copy yet, one that runs included.
  canImport,

  /// The history of Reports, which the audit log leads to.
  moderationHistory,

  /// The server can switch raised hands off.
  raisedHandsSwitch,

  /// Somebody hosts this Space, and the viewer is its owner.
  hosted,

  /// [hosted], in an app that has a way to the plan.
  hostPlan,

  /// [hosted], in the app of a phone, which only says where to go.
  hostPhone,

  /// Left out where no listener can be had, see [listenerLeftOutProvider].
  callListener,

  /// The server has encrypted calls to allow or forbid.
  encryptedCalls,

  /// The Space can keep up with a Discord server, or does.
  discordSync,
}

bool _open(Ref ref, SettingsGate gate) => switch (gate) {
  SettingsGate.spotifyConfigured => _spotifyConfigured(ref),
  SettingsGate.spotifyLinked =>
    _spotifyConfigured(ref) &&
        ref.watch(spotifyLinkStatusProvider) is SpotifyConnected,
  SettingsGate.steamLinked =>
    ref.watch(myLinkedAccountsProvider).valueOrNull?.any((l) => l.isSteam) ??
        false,
  SettingsGate.listening => ref.watch(
    connectionsOfferedProvider.select((offered) => offered.listening),
  ),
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
  SettingsGate.administrator => SpaceAccess(
    ref.watch(myPermissionsProvider),
  ).isAdministrator,
  SettingsGate.owner => ref.watch(roleLadderProvider).isOwner,
  SettingsGate.hasImport => ref.watch(hasImportProvider),
  SettingsGate.canImport =>
    ref.watch(roleLadderProvider).isOwner && !ref.watch(hasImportProvider),
  SettingsGate.moderationHistory => SpaceAccess(
    ref.watch(myPermissionsProvider),
  ).canReadHistory,
  SettingsGate.raisedHandsSwitch => ref.watch(raisedHandsSwitchableProvider),
  SettingsGate.hosted => _hosted(ref),
  SettingsGate.hostPlan => _hosted(ref) && !ref.watch(phoneAppProvider),
  SettingsGate.hostPhone => _hosted(ref) && ref.watch(phoneAppProvider),
  SettingsGate.callListener => !ref.watch(listenerLeftOutProvider),
  SettingsGate.encryptedCalls =>
    ref.watch(spaceEncryptedCallsProvider).valueOrNull != null,
  SettingsGate.discordSync => ref.watch(discordSyncShownProvider),
};

bool _hosted(Ref ref) =>
    ref.watch(hostProvider.select((host) => host.valueOrNull != null));

bool _spotifyConfigured(Ref ref) =>
    ref.watch(spotifyClientIdProvider.select((id) => id.isNotEmpty));

/// [personalSettingsIndex] minus what this build and account cannot show.
final personalSearchEntriesProvider = Provider.autoDispose<List<SettingsEntry>>(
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
