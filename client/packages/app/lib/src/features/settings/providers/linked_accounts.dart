// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's linked accounts, and the pieces the Connections section needs
/// around them.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../external_link.dart';
import '../../../providers/providers.dart';
import '../../move_server/providers/claim_requests.dart';
import '../../../providers/session_scope.dart';

/// What the caller has linked, refetched when invalidated.
final myLinkedAccountsProvider =
    FutureProvider.autoDispose<List<api.LinkedAccount>>(
      (ref) => ref.watch(apiProvider).myLinkedAccounts(),
    );

/// Asks again what is linked, and what those links brought.
void refreshMyLinks(ProviderContainer container) {
  container.invalidate(myLinkedAccountsProvider);
  container.invalidate(myClaimsProvider);
}

/// Set once the server answers 501 to a link start: it has no Discord app.
final discordLinkUnavailableProvider = StateProvider<bool>((ref) {
  followSession(ref);
  return false;
});

/// Set once the server answers 501 to a Slack link start.
final slackLinkUnavailableProvider = StateProvider<bool>((ref) {
  followSession(ref);
  return false;
});

/// Set once the server answers 501 to a Steam link start: it has no Steam key.
final steamLinkUnavailableProvider = StateProvider<bool>((ref) {
  followSession(ref);
  return false;
});

/// Where the authorize URL opens; replaced in tests.
final externalUrlLauncherProvider = Provider<ExternalUrlLauncher>(
  (ref) => defaultExternalUrlLauncher,
);
