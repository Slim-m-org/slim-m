// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Discord, Slack and Steam links' hand-back from the browser page: the
/// `slimm://discord-link?code=&server=` link the OS delivers (see
/// `deep_links.dart`), and the web client's `/link/discord?code=` redirect.
/// Both only finish the link for the account that is signed in; the server
/// refuses any other, so the link names the server to reach the right one.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/settings/providers/discord_link_finish.dart';
import 'features/settings/providers/link_finish.dart' show linkCodeQuery;
import 'features/settings/providers/slack_link_finish.dart';
import 'features/settings/providers/steam_link_finish.dart';
import 'features/first_run/providers/first_run_controller.dart'
    show oldMessagesPageWaits;
import 'features/join_wait/providers/join_wait_controller.dart';
import 'link_query.dart';
import 'routing/routes.dart';

enum LinkService { discord, slack, steam }

/// A code the browser page handed back, and the server that issued it when the link names one.
typedef LinkHandBack = ({LinkService service, String code, Uri? server});

bool isDiscordLinkDelivery(Uri uri) =>
    uri.scheme == 'slimm' && uri.host == discordLinkHost;

bool isSlackLinkDelivery(Uri uri) =>
    uri.scheme == 'slimm' && uri.host == slackLinkHost;

bool isSteamLinkDelivery(Uri uri) =>
    uri.scheme == 'slimm' && uri.host == steamLinkHost;

/// The hand-back in [uri], in either its `slimm://` or its web form, or null when it is neither.
LinkHandBack? parseLinkHandBack(Uri uri) {
  final service = _serviceOf(uri);
  final query = queryOrNull(uri);
  final code = query?[linkCodeQuery];
  if (service == null || code == null) return null;
  final server = Uri.tryParse(query?['server']?.trim() ?? '');
  final named = server != null && server.hasScheme && server.host.isNotEmpty;
  return (service: service, code: code, server: named ? server : null);
}

LinkService? _serviceOf(Uri uri) {
  if (isDiscordLinkDelivery(uri)) return LinkService.discord;
  if (isSlackLinkDelivery(uri)) return LinkService.slack;
  if (isSteamLinkDelivery(uri)) return LinkService.steam;
  if (uri.scheme == 'slimm') return null;
  return switch (uri.path) {
    discordLinkWebPath => LinkService.discord,
    slackLinkWebPath => LinkService.slack,
    steamLinkWebPath => LinkService.steam,
    _ => null,
  };
}

/// A code that arrived while no session could finish it, kept until one can.
class PendingLinkHandBack {
  LinkHandBack? _held;

  void hold(LinkHandBack handBack) => _held = handBack;

  LinkHandBack? take() {
    final held = _held;
    _held = null;
    return held;
  }
}

/// Plain mutable state rather than a notifier: the router's redirect reads it mid-build, where a provider may not be written.
final pendingLinkHandBackProvider = Provider<PendingLinkHandBack>(
  (ref) => PendingLinkHandBack(),
);

/// Hands [handBack] to the finisher of its service; [read] is a container's or a ref's.
Future<void> finishLinkHandBack(
  T Function<T>(ProviderListenable<T>) read,
  LinkHandBack handBack,
) => switch (handBack.service) {
  LinkService.discord => read(
    discordLinkFinisherProvider,
  ).completeDelivered(handBack.code),
  LinkService.slack => read(
    slackLinkFinisherProvider,
  ).completeDelivered(handBack.code),
  LinkService.steam => read(
    steamLinkFinisherProvider,
  ).completeDelivered(handBack.code),
};

/// Whether the outcome belongs on the page that asked for the link, which covers
/// the channels, and not in Settings: the one about old messages, or the wait
/// to be let in.
bool showsWhereAsked(
  T Function<T>(ProviderListenable<T>) read,
  LinkService service,
) =>
    service != LinkService.steam &&
    (read(joinWaitProvider).holds || oldMessagesPageWaits(read));

/// The router's hand-back step: finishes a web `/link/<service>?code=` visit or a parked code and
/// returns the page that shows the outcome; while signed out it parks the code instead.
///
/// The finish runs on a microtask because a redirect can run while the router is still being built.
String? claimLinkHandBack(Ref ref, Uri uri, {required bool signedIn}) {
  final pending = ref.read(pendingLinkHandBackProvider);
  final arrived = uri.scheme == 'slimm' ? null : parseLinkHandBack(uri);
  if (!signedIn) {
    if (arrived != null) pending.hold(arrived);
    return null;
  }
  final handBack = arrived ?? pending.take();
  if (handBack == null) return null;
  Future.microtask(() => finishLinkHandBack(ref.read, handBack));
  return showsWhereAsked(ref.read, handBack.service)
      ? Routes.channels
      : Routes.personalSettingsPane(connectionsPane);
}
