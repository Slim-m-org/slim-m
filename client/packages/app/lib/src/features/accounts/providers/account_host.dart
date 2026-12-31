// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Owns one container per account and decides which one is on screen.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show CrossTab;
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart' show databaseProvider;
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_flags.dart';
import 'account.dart';
import 'account_book.dart';
import 'account_databases.dart';
import 'account_ended.dart';
import '../../../invite_pending.dart' show carryPendingInvite;
import 'account_removal.dart';
import 'account_restore_retry.dart';
import 'account_runtime.dart';
import 'account_runtime_watch.dart';
import 'container_retirement.dart';
import 'account_slot.dart';
import 'account_store.dart';

export 'account_runtime.dart';

typedef RuntimeHook = Future<void> Function(AccountRuntime runtime);

class AccountHost extends ChangeNotifier {
  AccountHost({
    required this.store,
    required this.createContainer,
    required this.startServices,
    required this.onActivate,
    required this.readSession,
    required this.signOutRuntime,
    this.crossTab,
    this.databases,
    this.newDbFile = newDatabaseFile,
  });

  final AccountStore store;
  final ProviderContainer Function(AccountSlot slot) createContainer;

  /// Brings a container's sync, push and notifiers up without a window.
  final RuntimeHook startServices;

  /// Re-reads the shared preferences a container cached before it was shown.
  final RuntimeHook onActivate;

  /// Restores the account's stored session into its container.
  final Future<bool> Function(AccountRuntime runtime) readSession;

  /// Ends the session on the server and clears it locally.
  /// [deleteTrial] deletes a trial account on the server instead of only ending its session.
  final Future<bool> Function(AccountRuntime runtime, {bool deleteTrial})
  signOutRuntime;

  /// Serialises index writes across browser tabs; null where one process is the whole session.
  final CrossTab? crossTab;

  /// Deletes the databases of accounts that are gone; null leaves them on disk.
  final AccountDatabases? databases;
  final String Function() newDbFile;
  late final _book = AccountBook(
    store: store,
    openFiles: () => [for (final r in _runtimes) r.slot.databaseFile],
    newDbFile: newDbFile,
    crossTab: crossTab,
    databases: databases,
  );

  final List<AccountRuntime> _runtimes = [];
  AccountRuntime? _active;
  AccountRuntime? _returnTo;
  bool _disposed = false;

  AccountRuntime? get active => _active;

  /// Runtimes that have a server; an add flow before its server is chosen has none.
  List<AccountRuntime> get accounts => [
    for (final r in _runtimes)
      if (r.account != null) r,
  ];

  /// Every tracked container's runtime, an add flow's included; the root keeps a scope mounted for each.
  List<AccountRuntime> get runtimes => List.unmodifiable(_runtimes);

  bool get adding => _returnTo != null;

  /// The runtime an open add flow is filling in, until it signs in or is left.
  AccountRuntime? get _pendingAdd => _returnTo != null ? _active : null;

  /// Backing out of the add flow needs somewhere to land.
  bool get canCancelAdd => _returnTo != null;

  /// The account other than the active one that is in a call, if any.
  AccountRuntime? get callElsewhere {
    for (final r in _runtimes) {
      if (r.inCall && r != _active) return r;
    }
    return null;
  }

  /// The account that is in a call, on screen or not.
  AccountRuntime? get callRuntime {
    for (final r in _runtimes) {
      if (r.inCall) return r;
    }
    return null;
  }

  /// Whether a runtime other than [slot]'s is still signed in.
  bool otherAccountSignedIn(AccountSlot? slot) =>
      _runtimes.any((r) => r.slot != slot && r.signedIn);

  AccountRuntime? runtimeFor(String origin) {
    for (final r in _runtimes) {
      if (r.account?.origin == origin) return r;
    }
    return null;
  }

  /// A slot whose server choices are filed with this host.
  AccountSlot newSlot([Account? account]) =>
      AccountSlot(account: account, chooseServer: _fileServer);

  /// Builds the first container, which main shows while the rest start.
  ProviderContainer createFirst() {
    final slot = newSlot();
    final container = createContainer(slot);
    adoptFirst(container, slot);
    return container;
  }

  /// Registers the container [main] already built, before any account is known.
  AccountRuntime adoptFirst(ProviderContainer container, AccountSlot slot) {
    final runtime = _track(AccountRuntime(slot, container));
    _active = runtime;
    return runtime;
  }

  /// Loads the index, gives the first container the active account, and brings
  /// up the rest in the background.
  Future<void> start() async {
    await _book.load();
    await _begin();
    _retry.schedule();
    _book.sweepDatabases();
  }

  /// Every account filed on this device; null while the list could not be read.
  List<Account>? get filedAccounts => _book.filed;

  late final _retry = AccountRestoreRetry(
    needed: () => _needsRestoreRetry,
    read: _readAgain,
  );

  /// Whether what the launch could not read is still missing: the saved accounts, or an account's session.
  bool get _needsRestoreRetry {
    if (_disposed) return false;
    if (_book.unread) return _book.index.accounts.isEmpty;
    return _runtimes.any((r) => r.slot.restoreFailed);
  }

  /// Reads again what the launch could not, as when the keychain was locked then; does nothing once an account was filed meanwhile.
  Future<void> retryRestore() => _retry.now();

  Future<void> _readAgain() async {
    if (_book.unread) {
      if (!await _book.reload()) return;
      await _begin();
    } else {
      for (final runtime in [..._runtimes]) {
        if (runtime.slot.restoreFailed) await readSession(runtime);
      }
    }
    final first = _active;
    if (first != null && first.slot.account != null && !_disposed) {
      await onActivate(first);
    }
  }

  Future<void> _begin() async {
    final first = _active;
    final account = _book.index.active;
    if (first == null || account == null) return;
    final fileBefore = first.slot.databaseFile;
    first.slot.account = account;
    // A store opened while no account was known is on the default file, which may be another account's.
    if (fileBefore != account.dbFile) _reopenDatabase(first);
    await readSession(first);
    _watch(first);
    for (final other in _book.index.accounts) {
      if (other.origin == account.origin) continue;
      unawaited(_startBackground(other));
    }
    _changed();
  }

  Future<void> _startBackground(Account account) async {
    if (_disposed) return;
    final slot = newSlot(account);
    final runtime = _track(AccountRuntime(slot, createContainer(slot)));
    runtime.container.read(accountActiveProvider.notifier).state = false;
    await readSession(runtime);
    await startServices(runtime);
    _watch(runtime);
    _retry.schedule();
    _changed();
  }

  AccountRuntime _track(AccountRuntime runtime) {
    _runtimes.add(runtime);
    return runtime;
  }

  /// A server was chosen in a container; files it, replacing an unused account.
  Account _fileServer(AccountSlot slot, Uri server) {
    final origin = originOf(server);
    final runtime = _runtimeOf(slot);
    final previous = slot.account;
    final fileBefore = slot.databaseFile;
    // An unread saved sign-in may still be there, so that account is not ours to drop.
    final unread = slot.restoreFailed;
    final leaves = previous != null && !(runtime?.signedIn ?? false);
    final dropped = leaves && !unread ? previous : null;
    slot.restoreFailed = false;
    final (:account, :existed) = _book.choose(server, dropped: dropped);
    // An account filed with no container here is taken up by this one, database and all.
    if (runtime != null && existed && runtimeFor(origin) != null) {
      // Already filed here: land on that account, not on a duplicate.
      scheduleMicrotask(() => _mergeInto(runtime, origin));
    } else {
      scheduleMicrotask(() => _watchLate(slot));
      if (runtime != null && fileBefore != account.dbFile) {
        scheduleMicrotask(() => _reopenDatabase(runtime));
      }
    }
    unawaited(
      _book.saveChosen(account, dropped: dropped).then((saved) {
        _adoptStoredFile(slot, account, saved.stored);
        if (dropped != null) {
          _book.settleDropped(dropped, kept: saved.keptDropped);
        }
        if (leaves && (saved.keptDropped || unread)) _bringBack(previous);
      }),
    );
    return account;
  }

  /// Gives an account that stays filed, but lost its container, one of its own.
  void _bringBack(Account account) {
    if (_disposed || runtimeFor(account.origin) != null) return;
    unawaited(_startBackground(account));
  }

  /// Another tab filed this server first: its database file stays, so every tab caches into the same one.
  void _adoptStoredFile(AccountSlot slot, Account mine, Account? stored) {
    if (_disposed || stored == null || stored.dbFile == mine.dbFile) return;
    if (slot.account != mine) return;
    slot.account = stored;
    _book.adopt(stored);
    final runtime = _runtimeOf(slot);
    if (runtime != null) _reopenDatabase(runtime);
    _book.forgetDatabase(mine.dbFile);
    _changed();
  }

  /// The container opened its database before its server was chosen or changed, so it must reopen on the new file.
  void _reopenDatabase(AccountRuntime runtime) {
    if (_disposed || !_runtimes.contains(runtime)) return;
    runtime.container.invalidate(databaseProvider);
  }

  AccountRuntime? _runtimeOf(AccountSlot slot) {
    for (final r in _runtimes) {
      if (r.slot == slot) return r;
    }
    return null;
  }

  void _watchLate(AccountSlot slot) {
    final runtime = _runtimeOf(slot);
    if (runtime != null) _watch(runtime);
    _changed();
  }

  void _mergeInto(AccountRuntime duplicate, String origin) {
    final target = runtimeFor(origin);
    if (target == null) return;
    carryPendingInvite(duplicate.container, target.container);
    duplicate.slot.account = null;
    unawaited(switchTo(origin));
    _retire(duplicate);
  }

  void _watch(AccountRuntime runtime) => watchRuntime(
    runtime,
    onSessionChange: (signedIn) =>
        _onSessionChange(runtime, signedIn: signedIn),
    onUnread: _changed,
    onVoiceFlags: (next) => _onVoiceFlags(runtime, next),
  );

  void _onSessionChange(AccountRuntime runtime, {required bool signedIn}) {
    final wasSignedIn = runtime.signedIn;
    runtime.signedIn = signedIn;
    if (signedIn && runtime == _pendingAdd) _returnTo = null;
    if (signedIn && runtime == _active) _persistActive(runtime, signedIn: true);
    if (wasSignedIn && !signedIn && runtime == _active) {
      moveOnFromEndedSignIn(this, runtime);
    }
    _changed();
  }

  void _onVoiceFlags(AccountRuntime runtime, VoiceFlags next) {
    final live = next.state == VoiceSessionState.connected || next.rejoining;
    if (live == runtime.inCall) return;
    runtime.inCall = live;
    if (live) _leaveOtherCalls(runtime);
    _changed();
  }

  void _leaveOtherCalls(AccountRuntime joined) =>
      unawaited(leaveCallsOutside(joined.container));

  /// Hangs up every other account's call and waits for its teardown.
  ///
  /// The foreground service and the call system are one per process, so a call that ends after the next one has started would stop what the new one runs on.
  ///
  /// A call still connecting or a hang-up still tearing down counts, not only a live one.
  Future<void> leaveCallsOutside(ProviderContainer joining) => Future.wait([
    for (final other in _runtimes)
      if (!identical(other.container, joining))
        other.container.read(voiceControllerProvider.notifier).settleCall(),
  ]);

  /// Puts [origin]'s account on screen, dropping an add flow it interrupts.
  Future<void> switchTo(String origin) async {
    final next = runtimeFor(origin);
    if (next == null) return;
    final interrupted = _pendingAdd;
    await _activate(next);
    _returnTo = null;
    if (interrupted != null && interrupted != next) {
      await _discardIfUnused(interrupted);
    }
    _changed();
  }

  Future<void> _activate(AccountRuntime next) async {
    final previous = _active;
    if (previous == next) return;
    previous?.container.read(accountActiveProvider.notifier).state = false;
    next.container.read(accountActiveProvider.notifier).state = true;
    if (previous != null) _shown.markOnScreen(previous.container);
    _active = next;
    try {
      if (next.slot.restoreFailed) await readSession(next);
      await onActivate(next);
      _persistActive(next);
      _changed();
    } finally {
      if (previous != null) _shown.releaseAfterSwap(previous.container);
    }
  }

  /// Remembers [runtime] as the account in front, once it has one filed.
  void _persistActive(AccountRuntime runtime, {bool signedIn = false}) {
    final account = runtime.account;
    if (account != null) _book.persistActive(account, signedIn: signedIn);
  }

  /// Mounts an empty container at onboarding; sign-in runs unchanged inside it.
  /// [prepare] gets it before it is on screen, as for a Space already picked.
  Future<void> beginAdd({
    void Function(ProviderContainer container)? prepare,
  }) async {
    final current = _active;
    if (current == null) return;
    final slot = newSlot();
    final runtime = _track(AccountRuntime(slot, createContainer(slot)));
    await startServices(runtime);
    prepare?.call(runtime.container);
    _returnTo = current;
    await _activate(runtime);
  }

  /// Leaves the add flow, dropping its account if it never signed in.
  Future<void> cancelAdd() async {
    final back = _returnTo;
    final pending = _active;
    if (back == null || pending == null) return;
    _returnTo = null;
    await _activate(back);
    await _discardIfUnused(pending);
  }

  Future<void> _discardIfUnused(AccountRuntime pending) async {
    if (pending.signedIn) return;
    final account = pending.account;
    final kept = account != null && await _book.discardUnused(account);
    _retire(pending, gone: kept ? null : account);
    if (kept) _bringBack(account);
  }

  /// Ends the session on the server and, when another account remains,
  /// removes this one from the list. False when a trial account was to be
  /// deleted and was not, which leaves it as it was.
  Future<bool> signOut(String origin, {bool deleteTrial = false}) async {
    final runtime = runtimeFor(origin);
    final account = runtime?.account;
    if (runtime == null || account == null) return true;
    if (runtime.signedIn &&
        !await signOutRuntime(runtime, deleteTrial: deleteTrial)) {
      return false;
    }
    if (accounts.length > 1) await removeAccount(origin);
    return true;
  }

  /// Takes this account out of the list and forgets its session.
  Future<void> removeAccount(String origin) async {
    final runtime = runtimeFor(origin);
    final account = runtime?.account;
    if (runtime == null || account == null) return;
    final others = accounts.where((r) => r != runtime).toList();
    final withoutRemoved = _book.remove(origin);
    await forgetSavedSignIn(store, runtime, account);
    await withoutRemoved;
    if (_active == runtime) {
      if (others.isNotEmpty) {
        await _activate(
          others.firstWhere((r) => r.signedIn, orElse: () => others.first),
        );
      } else {
        await beginFresh();
      }
    }
    await eraseAccountTraces(runtime);
    _retire(runtime, gone: account);
  }

  /// An empty first-run container, for when the last account is removed.
  Future<void> beginFresh() async {
    final slot = newSlot();
    final runtime = _track(AccountRuntime(slot, createContainer(slot)));
    await startServices(runtime);
    await _activate(runtime);
  }

  /// [gone] is the account that left the list with it, whose database goes once the container has closed.
  void _retire(AccountRuntime runtime, {Account? gone}) {
    if (!_runtimes.remove(runtime)) return;
    for (final cancel in runtime.cancels) {
      cancel();
    }
    runtime.cancels.clear();
    final closed = _shown.closeWhenUnshown(runtime.container);
    if (gone != null) {
      unawaited(closed.then((_) => _book.forgetDatabase(gone.dbFile)));
    }
    _changed();
  }

  final _shown = ContainerRetirement();

  bool _notifyQueued = false;

  /// Deferred a microtask, because a container's listeners can fire while the
  /// widget tree is building and a listener must not mark that tree dirty.
  void _changed() {
    if (_disposed || _notifyQueued) return;
    _notifyQueued = true;
    scheduleMicrotask(() {
      _notifyQueued = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _retry.dispose();
    _book.dispose();
    for (final r in _runtimes) {
      for (final cancel in r.cancels) {
        cancel();
      }
    }
    super.dispose();
  }

  @visibleForTesting
  String debugIndexJson() => jsonEncode(_book.index.toJson());

  /// Every tracked container, including an add flow's before it has a server.
  @visibleForTesting
  int get debugRuntimeCount => _runtimes.length;
}
