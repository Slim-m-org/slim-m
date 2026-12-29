// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a removed account leaves on the device besides its database.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart'
    show serverUrlProvider, sessionProvider;
import '../../../providers/session_media_caches.dart';
import 'account.dart';
import 'account_runtime.dart';
import 'account_store.dart';
import 'person_departure.dart';

/// The saved sign-ins of [account]; one that will not delete lingers, the rest still goes.
Future<void> forgetSavedSignIn(
  AccountStore store,
  AccountRuntime runtime,
  Account account,
) async {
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

/// The media kept for [runtime]'s account, and what was saved for its person.
Future<void> eraseAccountTraces(AccountRuntime runtime) async {
  final read = runtime.container.read;
  await clearSessionMediaCaches(read);
  // Signed out already, after a server that ended the session, the device's note says who it was.
  final userId =
      read(sessionProvider).tokens?.userId ??
      await personLeftBehind(read, read(serverUrlProvider));
  await forgetPersonOnDevice(read, userId);
}
