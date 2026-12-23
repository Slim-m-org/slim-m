// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a removed account leaves on the device besides its database.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../diagnostics/debug_log.dart' show debugLogProvider;
import '../../../providers/providers.dart'
    show keyStoreProvider, sessionProvider;
import '../../../providers/session_media_caches.dart';
import '../../voice/providers/jellyfin_credential_store.dart';
import 'account.dart';
import 'account_runtime.dart';
import 'account_store.dart';

/// The saved sign-ins of [account]; one that will not delete lingers, the rest still goes.
Future<void> forgetSavedSignIn(
  AccountStore store,
  AccountRuntime runtime,
  Account account,
) async {
  await JellyfinCredentialStore(
    runtime.container.read(keyStoreProvider),
  ).forgetAll(runtime.container.read(sessionProvider).tokens?.userId);
  try {
    await store.deleteSession(account);
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      "Could not delete a removed account's saved sign-in; the entry may linger",
      error,
      stack,
    );
  }
}

/// The media kept for [runtime]'s account, and its log.
Future<void> eraseAccountTraces(AccountRuntime runtime) async {
  await clearSessionMediaCaches(runtime.container.read);
  await runtime.container.read(debugLogProvider.notifier).erase();
}
