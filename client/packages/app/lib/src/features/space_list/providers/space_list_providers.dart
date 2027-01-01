// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The list of Spaces as the accounts feed it and the UI reads it (decision 0174).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart' show AppToastSeverity;
import 'package:slimm_platform/platform.dart' show KeyStore;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../providers/server_info.dart';
import '../../../providers/sync_controller.dart';
import '../../../providers/toasts.dart';
import '../../../providers/web_session.dart';
import '../../accounts/providers/account.dart' show originOf;
import '../../accounts/providers/account_host.dart';
import '../../accounts/providers/account_services.dart' show ProviderReader;
import '../../accounts/providers/account_slot.dart';
import '../../auth/providers/first_contact.dart';
import 'space_list_keeper.dart';
import 'space_list_lock.dart';
import 'space_list_records.dart';
import 'space_list_state.dart';

/// One for the whole app; null in a container with no [AccountHost], which every widget test is.
final spaceListKeeperProvider = Provider<SpaceListKeeper?>((ref) => null);

/// The keeper, for whatever draws it: it is the same object after each change, so every one notifies.
class SpaceListChanges extends AutoDisposeNotifier<SpaceListKeeper?> {
  @override
  SpaceListKeeper? build() {
    final keeper = ref.watch(spaceListKeeperProvider);
    if (keeper == null) return null;
    void changed() => state = keeper;
    keeper.addListener(changed);
    ref.onDispose(() => keeper.removeListener(changed));
    return keeper;
  }

  @override
  bool updateShouldNotify(SpaceListKeeper? previous, SpaceListKeeper? next) =>
      true;
}

final spaceListProvider =
    NotifierProvider.autoDispose<SpaceListChanges, SpaceListKeeper?>(
      SpaceListChanges.new,
      name: 'spaceList',
    );

/// Whether this container's account is the one in the official Space, by the address it is filed under.
bool isOfficialSpace(ProviderReader read) {
  final origin = read(accountSlotProvider)?.account?.origin;
  return origin != null &&
      (read(spaceListKeeperProvider)?.host.isOfficial(origin) ?? false);
}

/// Feeds the keeper from one account: what its Space is called, and that the list changed elsewhere.
final spaceListWatchProvider = Provider<void>((ref) {
  final keeper = ref.watch(spaceListKeeperProvider);
  if (keeper == null) return;
  ref.listen(effectiveMeProvider, (_, _) => keeper.spacesChanged());
  if (ref.watch(sessionProvider).isSignedIn) {
    ref.listen(serverInfoProvider, (_, _) => keeper.spacesChanged());
  }
  // Another Space saying that the list changed says nothing about it.
  void syncIfOfficial() {
    if (isOfficialSpace(ref.read)) unawaited(keeper.sync());
  }

  ref.listen(syncResyncProvider, (_, _) => syncIfOfficial());
  final changes = ref.watch(liveEventsProvider).listen((event) {
    if (event is SpaceListChanged) syncIfOfficial();
  });
  ref.onDispose(changes.cancel);
});

/// The keeper over [host]'s accounts, following them from now on.
SpaceListKeeper createSpaceListKeeper(
  KeyStore keys,
  AccountHost host,
  Uri official, {
  WebSessionMode? mode,
  SpaceListKeyMaker makeKey = makeSpaceListKey,
}) {
  final keeper = SpaceListKeeper(
    makeKey: makeKey,
    store: SpaceListStore(keys, mode: mode ?? webSessionModeFor(official)),
    host: SpaceListHost(
      official: official,
      account: () => _officialAccount(host, official),
      spaces: () => [for (final r in host.accounts) _deviceSpace(r)],
      leave: (origin) =>
          AppLog.scoped(() => origin, () => _leaveQuietly(host, origin)),
    ),
  );
  host.addListener(keeper.spacesChanged);
  return keeper;
}

OfficialAccount? _officialAccount(AccountHost host, Uri official) {
  if (!official.isScheme('https')) return null;
  final container = host.runtimeFor(originOf(official))?.container;
  final userId = container?.read(sessionProvider).tokens?.userId;
  return container == null || userId == null
      ? null
      : OfficialAccount(userId: userId, api: container.read(apiProvider));
}

DeviceSpace _deviceSpace(AccountRuntime runtime) {
  final account = runtime.account!;
  final container = runtime.container;
  // Only what somebody already asked for: looking must never be what contacts a server.
  final me = container.exists(effectiveMeProvider)
      ? container.read(effectiveMeProvider)
      : null;
  final info = container.exists(serverInfoProvider)
      ? container.read(serverInfoProvider).valueOrNull
      : null;
  return DeviceSpace(
    origin: account.origin,
    address: account.serverUrl,
    signedIn: runtime.signedIn,
    username: me?.username,
    name: info?.displayName,
    trial: me?.trial ?? false,
  );
}

Future<bool> _leaveQuietly(AccountHost host, String origin) async {
  final runtime = host.runtimeFor(origin);
  if (runtime == null) return true;
  if (runtime.inCall) return false;
  if (runtime.signedIn) {
    try {
      final store = await runtime.container.read(storeProvider.future);
      if (await store.unsentCount() > 0) return false;
      if ((await store.drafts()).isNotEmpty) return false;
    } on Object catch (error, stack) {
      reportFailure(LogTag.data, 'count unsent messages', error, stack);
      return false;
    }
  }
  return host.signOut(origin);
}

/// What the settings can offer; [cannot] while the official Space keeps no lists.
enum SpaceListHere { cannot, noAccount, off, notOpen, on }

/// Asks the official Space only where this device does not know already.
final spaceListHereProvider = FutureProvider.autoDispose<SpaceListHere>((
  ref,
) async {
  final (person, on, isOpen) = ref.watch(
    spaceListProvider.select(
      (keeper) => (
        keeper?.host.account()?.userId,
        keeper?.saved.on ?? false,
        keeper != null &&
            keeper.saved.keys.isNotEmpty &&
            keeper.problem != SpaceListProblem.notOpen,
      ),
    ),
  );
  final keeper = ref.read(spaceListKeeperProvider);
  if (keeper == null) return SpaceListHere.cannot;
  final account = keeper.host.account();
  if (person == null || account == null) return SpaceListHere.noAccount;
  if (on) return isOpen ? SpaceListHere.on : SpaceListHere.notOpen;
  try {
    return await keeper.host.logged(account.api.keepsSpaceList)
        ? SpaceListHere.notOpen
        : SpaceListHere.off;
  } on NotFoundException {
    return SpaceListHere.cannot;
  }
});

/// Tells the keeper that somebody just signed in; it never holds up the sign-in.
///
/// The password goes no further than here, unless this is the official Space.
void noteSignedIn(
  ProviderReader read, {
  required String username,
  required String password,
}) {
  final keeper = read(spaceListKeeperProvider);
  final account = read(accountSlotProvider)?.account;
  if (keeper == null || account == null) return;
  final space = ListedSpace(
    address: account.serverUrl,
    name: account.serverUrl.host,
    username: username,
  );
  keeper.host.logged(
    () => unawaited(
      (isOfficialSpace(read)
              ? keeper.officialSignedIn(space, password)
              : keeper.spaceSignedIn(space))
          .catchError(
            ignoreError(LogTag.auth, 'Could not follow the list of Spaces'),
          ),
    ),
  );
}

/// Locks the list again after the password was changed here; done before the change shows as done.
Future<void> notePasswordChanged(
  ProviderReader read, {
  required String current,
  required String next,
}) async {
  final keeper = read(spaceListKeeperProvider);
  if (keeper == null || !isOfficialSpace(read)) return;
  await keeper.host.logged(
    () => keeper
        .passwordChanged(current: current, next: next)
        .catchError(
          ignoreError(
            LogTag.auth,
            'Could not lock the list of Spaces with the new password',
          ),
        ),
  );
}

/// The username the sign-in form starts with, for a Space tapped on the list.
final offeredUsernameProvider = StateProvider<String?>((ref) {
  onPersonChange(ref, (_) => ref.invalidateSelf());
  return null;
});

/// Puts [space]'s sign-in on screen. Its address is not saved: signing in does that, as for any first visit.
Future<void> openOfferedSpace(AccountHost host, ListedSpace space) =>
    host.beginAdd(
      prepare: (container) {
        container.read(offeredUsernameProvider.notifier).state = space.username;
        container.read(chosenServerProvider.notifier).restore(space.address);
      },
    );

/// Puts the official Space on screen: its account if one is filed here, its sign-in otherwise.
Future<void> goToOfficialSpace(AccountHost host, Uri official) async {
  final origin = originOf(official);
  if (host.runtimeFor(origin) != null) return host.switchTo(origin);
  final keyStore = host.active?.container.read(keyStoreProvider);
  final unmet = keyStore != null && await neverSignedIn(keyStore, official);
  await host.beginAdd(
    prepare: (container) {
      container.read(chosenServerProvider.notifier).restore(official);
      if (!unmet) return;
      unawaited(
        noteFirstContact(
          container.read(firstContactServersProvider.notifier),
          container.read(keyStoreProvider),
          official,
        ),
      );
    },
  );
}

/// Forgets the list on this device when [userId] signed out of the official Space for good.
Future<void> forgetSpaceListOf(ProviderReader read, String? userId) async {
  final keeper = read(spaceListKeeperProvider);
  if (keeper == null) return;
  if (!keeper.host.isOfficial(originOf(read(serverUrlProvider)))) return;
  await keeper.personLeft(userId);
}

/// Said wherever somebody still follows a list that is no longer kept.
String noListsKept(String official) =>
    '$official no longer keeps lists of Spaces. You can switch this off.';

/// Why a change made here is not on the other devices yet; null when it is, or none was made.
String? unwrittenSentence(SpaceListKeeper keeper) {
  if (!keeper.saved.unwritten) return null;
  final official = keeper.host.official.host;
  return switch (keeper.problem) {
    null => null,
    SpaceListProblem.notReached =>
      'Could not reach $official. Your other devices update once it responds.',
    SpaceListProblem.notOpen =>
      'Your other devices update once you open the list in Settings.',
    SpaceListProblem.notKept => noListsKept(official),
    SpaceListProblem.tooNew || SpaceListProblem.tooBig =>
      'Your other devices are not updating yet. See Settings.',
  };
}

/// Takes a Space off this device or off all of them, and says so when the others do not know yet.
Future<void> removeListedSpace(
  AccountHost host,
  String origin, {
  required bool everywhere,
  Future<bool> Function()? signOut,
}) async {
  final keeper = host.active?.container.read(spaceListKeeperProvider);
  if (keeper == null) return;
  if (!await keeper.remove(origin, everywhere: everywhere, signOut: signOut)) {
    return;
  }
  final late = everywhere ? unwrittenSentence(keeper) : null;
  if (late == null) return;
  // Whatever is on screen by now: signing out may have taken the Space it was asked in away.
  host.active?.container
      .read(toastsProvider.notifier)
      .show(late, severity: AppToastSeverity.error, duration: Duration.zero);
}
