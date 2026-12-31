// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Leaves a Space whose server ended the sign-in for one still signed in.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, SessionEnd, ignoreError;

import '../../../providers/providers.dart'
    show preferencesProvider, serverUrlProvider, sessionProvider;
import '../../../providers/server_info.dart';
import '../../../providers/toasts.dart';
import '../../channels/providers/last_text_channel.dart';
import '../../join_wait/providers/join_wait_controller.dart'
    show joinWaitingKey;
import 'account_host.dart';

/// [ended] stays listed, with its drafts and the reason its sign-in page gives.
/// An account still waiting to be let in stays in front, so that reason is read.
void moveOnFromEndedSignIn(AccountHost host, AccountRuntime ended) {
  final account = ended.account;
  if (account == null) return;
  final read = ended.container.read;
  final end = read(sessionProvider).lastEnd;
  switch (end) {
    // The person's own doing, which has its own way on.
    case null || SessionEnd.byUser || SessionEnd.signInAgain:
    case SessionEnd.otherTab:
      return;
    default:
  }
  final waitingKey = joinWaitingKey(read(serverUrlProvider));
  if (read(preferencesProvider).valueOrNull?.getBool(waitingKey) ?? false) {
    return;
  }
  final next = host.accounts.where((r) => r != ended && r.signedIn).firstOrNull;
  if (next == null) return;
  final name =
      read(serverInfoProvider).valueOrNull?.displayName ??
      account.serverUrl.host;
  // Whoever is typing must not go on into another Space's composer.
  next.container.read(forcedChannelProvider.notifier).state = next.container
      .read(lastTextChannelProvider);
  unawaited(
    host
        .switchTo(next.account!.origin)
        .then((_) {
          next.container
              .read(toastsProvider.notifier)
              .show(
                end == SessionEnd.accountDeleted
                    ? 'Your account on $name was deleted.'
                    : 'You were signed out of $name.',
                duration: Duration.zero,
              );
        })
        .then(
          (_) {},
          onError: ignoreError(
            LogTag.auth,
            'Could not switch to another Space',
          ),
        ),
  );
}
