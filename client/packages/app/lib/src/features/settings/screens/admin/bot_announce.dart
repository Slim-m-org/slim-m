// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Announce the Space again": a bot written for Discord often sets itself up only when it is
/// invited while running, and here a bot is in the Space from the moment it is made.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../api_failure.dart';
import '../../../../format.dart';
import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/server_info.dart';
import '../../../../providers/toasts.dart';
import '../../../../widgets/confirm_dialog.dart';

const announceToBotLabel = 'Announce the Space again';

/// Whether the action is offered at all; a bot that is not connected still shows it, unusable.
bool canAnnounceToBot(WidgetRef ref, api.Bot bot) {
  final served = ref.watch(serverInfoProvider).valueOrNull?.capabilities;
  return !bot.isRevoked &&
      (served?.contains(api.discordApi) ?? false) &&
      ref.watch(myPermissionsProvider).hasPermission(Perm.manageServer);
}

Future<bool> confirmAnnounceToBot(BuildContext context) => confirmChoice(
  context,
  title: '$announceToBotLabel?',
  message: 'For bots that only set up when they are invited.',
  confirmLabel: 'Announce',
);

/// Null when the bot was told, else the sentence to show at its row.
Future<String?> announceToBot(ProviderContainer container, api.Bot bot) async {
  final whatFailed = 'announce the Space to ${api.notForLog(bot.displayName)}';
  try {
    await container.read(apiProvider).announceToBot(bot.userId);
    container
        .read(toastsProvider.notifier)
        .show(
          'Space announced to ${bot.displayName}.',
          severity: AppToastSeverity.success,
        );
    return null;
  } on api.ConflictException catch (e, s) {
    final sentence = reportFailureSentence(api.LogTag.ui, whatFailed, e, s);
    if (e.code != api.botNotConnectedCode) return sentence;
    container.invalidate(botsProvider);
    return 'Could not $whatFailed: it is not connected as a Discord bot.';
  } on api.RateLimitedException catch (e, s) {
    final sentence = reportFailureSentence(api.LogTag.ui, whatFailed, e, s);
    final wait = e.retryAfter;
    if (wait == null) return sentence;
    return 'Could not $whatFailed: this was done too often. '
        'Try again in ${formatRemaining(wait)}.';
  } on Object catch (e, s) {
    return reportFailureSentence(api.LogTag.ui, whatFailed, e, s);
  }
}
