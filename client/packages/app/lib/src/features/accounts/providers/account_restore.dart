// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Startup for a host-managed install: the fresh-install wipe, then each
/// account's stored session into its own container.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_platform/platform.dart';

import '../../../providers/fresh_install.dart';
import '../../auth/providers/first_contact.dart';
import '../../../providers/providers.dart';
import '../../../providers/web_session.dart';
import 'account_host.dart';
import 'account_store.dart';

/// Clears a keychain left over from a deleted install, the way [restoreSession]
/// does, and reports whether this launch is that first one.
///
/// Guarded like [restoreSession]: a broken store must reach sign-in, not crash launch.
Future<bool> wipeKeychainOnFreshInstall(ProviderContainer container) async {
  try {
    await migrateLegacyFileSecretsIfNeeded();
    final prefs = await container.read(preferencesProvider.future);
    final outcome = await settleFirstLaunch(
      prefs: prefs,
      flagKey: hasLaunchedBeforeKey,
      stores: leftoverSecretStores(container),
      probe: const [accountIndexHandle, serverUrlHandle, sessionTokenHandle],
      environment: container.read(firstLaunchEnvironmentProvider),
    );
    if (outcome != FirstLaunchOutcome.wiped) return false;
    container.read(isFreshInstallProvider.notifier).state = true;
    return true;
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      'Could not clear leftover sign-ins from a previous install',
      error,
      stack,
    );
    return false;
  }
}

/// Restores [runtime]'s server and session. Never deletes what it cannot read:
/// a failure leaves the account signed out this run and flags a retry on activation.
Future<bool> restoreAccountSession(
  AccountStore store,
  AccountRuntime runtime,
) async {
  final account = runtime.account;
  if (account == null) return false;
  final container = runtime.container;
  container.read(chosenServerProvider.notifier).restore(account.serverUrl);
  // The mark only: a Space with no pinned key is not thereby new here.
  await recallFirstContact(
    container.read(firstContactServersProvider.notifier),
    container.read(keyStoreProvider),
    account.serverUrl,
  );
  try {
    final stored = await store.readSession(account);
    // The container may have been pointed at another server while the store answered.
    if (runtime.account != account) return false;
    runtime.slot.restoreFailed = false;
    // A sign-in made by hand since then is newer than what the store kept.
    if (container.read(sessionProvider).isSignedIn) return true;
    if (stored == null) return false;
    final tokens = sessionFromStored(
      container.read(webSessionModeProvider),
      stored,
    );
    if (tokens == null) {
      await store.deleteSession(account);
      return false;
    }
    container.read(sessionProvider).set(tokens);
    moveStoredPairToCookie(container, tokens);
    return true;
  } catch (error, stack) {
    reportFailure(LogTag.auth, 'restore the saved session', error, stack);
    if (runtime.account == account) runtime.slot.restoreFailed = true;
    return false;
  }
}
