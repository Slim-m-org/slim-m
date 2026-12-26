// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finishing a Slack link in the app (decision 0164): its link constants and
/// the finisher built on the shared [LinkFinisher].
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'link_finish.dart';
import 'linked_accounts.dart';
import 'settings_actions.dart';

/// The host of the `slimm://` link the browser page opens.
const slackLinkHost = 'slack-link';

/// The web client's path for the same hand-back, under its own base path.
const slackLinkWebPath = '/link/slack';

final slackLinkStatusProvider =
    NotifierProvider<LinkStatusController, LinkStatus>(
      LinkStatusController.new,
    );

final slackLinkFinisherProvider = Provider<LinkFinisher>((ref) {
  final finisher = LinkFinisher(
    service: 'Slack',
    completeLink: (code) =>
        ref.read(settingsActionsProvider).completeSlackLink(code),
    status: ref.read(slackLinkStatusProvider.notifier),
    onLinked: () => ref.invalidate(myLinkedAccountsProvider),
  );
  ref.onDispose(finisher.close);
  return finisher;
});
