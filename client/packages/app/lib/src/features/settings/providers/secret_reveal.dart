// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One-time secrets, held outside any widget so they survive the row or
/// screen that asked for them unmounting before the request answers.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import 'ready_bots.dart';

/// A freshly minted webhook and the delivery URL it is posted to.
typedef WebhookReveal = ({api.NewWebhook created, Uri url});

/// A freshly issued bot token, and what its compose file needs beside it.
class BotReveal {
  const BotReveal(
    this.created, {
    this.ready,
    this.settings = const {},
    this.isReissue = false,
  });

  final api.NewBot created;

  /// Which of slim-m's own bots it is; null for any other program.
  final ReadyBot? ready;

  /// What [ready] cannot start without, by name; it never leaves this device but in the file.
  final Map<String, String> settings;

  /// The bot is older than this token, so only the admin knows which program it is.
  final bool isReissue;

  BotReveal asBot(ReadyBot? ready, [Map<String, String> settings = const {}]) =>
      BotReveal(
        created,
        ready: ready,
        settings: settings,
        isReissue: isReissue,
      );
}

/// The only copy of a freshly issued bot token, until the admin dismisses it.
final botSecretRevealProvider = StateProvider<BotReveal?>((ref) {
  // Per account, so a secret never outlives the sign-in that created it.
  followSession(ref);
  return null;
});

/// The only copy of a freshly minted or rotated webhook URL, until dismissed.
final webhookSecretRevealProvider = StateProvider<WebhookReveal?>((ref) {
  followSession(ref);
  return null;
});

/// Shows [created]'s delivery URL, resolved against the connected server.
void revealWebhookSecret(ProviderContainer container, api.NewWebhook created) {
  final url = container.read(apiProvider).baseUrl.resolve(created.deliveryPath);
  container.read(webhookSecretRevealProvider.notifier).state = (
    created: created,
    url: url,
  );
}
