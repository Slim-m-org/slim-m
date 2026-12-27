// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What differs between Discord, Slack and Steam when linking one, and how a
/// link is begun.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../discord_link_callback.dart' show LinkService;
import '../../../external_link.dart';
import 'discord_link_finish.dart';
import 'link_finish.dart';
import 'linked_accounts.dart';
import 'settings_actions.dart';
import 'slack_link_finish.dart';
import 'steam_link_finish.dart';

extension LinkServiceLinking on LinkService {
  String get label => switch (this) {
    LinkService.discord => 'Discord',
    LinkService.slack => 'Slack',
    LinkService.steam => 'Steam',
  };

  NotifierProvider<LinkStatusController, LinkStatus> get status =>
      switch (this) {
        LinkService.discord => discordLinkStatusProvider,
        LinkService.slack => slackLinkStatusProvider,
        LinkService.steam => steamLinkStatusProvider,
      };

  Provider<LinkFinisher> get finisher => switch (this) {
    LinkService.discord => discordLinkFinisherProvider,
    LinkService.slack => slackLinkFinisherProvider,
    LinkService.steam => steamLinkFinisherProvider,
  };

  StateProvider<bool> get unavailable => switch (this) {
    LinkService.discord => discordLinkUnavailableProvider,
    LinkService.slack => slackLinkUnavailableProvider,
    LinkService.steam => steamLinkUnavailableProvider,
  };

  Future<api.LinkStart> begin(SettingsActions actions) => switch (this) {
    LinkService.discord => actions.startDiscordLink(),
    LinkService.slack => actions.startSlackLink(),
    LinkService.steam => actions.startSteamLink(),
  };

  Future<void> unlink(SettingsActions actions) => switch (this) {
    LinkService.discord => actions.unlinkDiscord(),
    LinkService.slack => actions.unlinkSlack(),
    LinkService.steam => actions.unlinkSteam(),
  };

  /// Who is linked, in words a person knows; never Slack's raw id.
  String nameOf(api.LinkedAccount account) => switch (this) {
    LinkService.discord => discordLabel(account),
    LinkService.slack => slackLabel(account),
    LinkService.steam => account.username,
  };
}

/// The display name beside the username when there is one.
String discordLabel(api.LinkedAccount link) => link.displayName == null
    ? link.username
    : '${link.displayName} (${link.username})';

/// `Nick, Example Studio`, or what is known of that.
String slackLabel(api.LinkedAccount link) {
  final known = [?link.displayName, ?link.workspace];
  return known.isEmpty ? 'Linked' : known.join(', ');
}

/// Opens [service]'s sign-in page in the browser and waits for it to come back.
/// Closing the dialog meanwhile ends the attempt before the browser opens.
Future<void> startLink(ProviderContainer container, LinkService service) async {
  final status = container.read(service.status.notifier);
  status.set(const LinkStarting());
  try {
    final start = await service.begin(container.read(settingsActionsProvider));
    if (status.current is! LinkStarting) return;
    status.waitFor(start.lifetime ?? linkVisitLifetime);
    await openExternalHttpUrl(
      start.url,
      launcher: container.read(externalUrlLauncherProvider),
    );
  } on api.NotConfiguredException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'Could not start the ${service.label} link',
      error,
      stack,
    );
    container.read(service.unavailable.notifier).state = true;
    status.set(const LinkIdle());
  } on api.ApiException catch (error, stack) {
    status.set(
      LinkFailed(
        reportFailureSentence(
          api.LogTag.ui,
          'start linking ${service.label}',
          error,
          stack,
        ),
      ),
    );
  }
}
