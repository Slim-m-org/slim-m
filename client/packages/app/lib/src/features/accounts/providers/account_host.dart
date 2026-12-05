// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Owns one container per account and decides which one is on screen.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show CrossTab;
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart'
    show
        databaseProvider,
        keyStoreProvider,
        sessionProvider,
        sessionRestoreNoteProvider;
import '../../../diagnostics/debug_log.dart' show debugLogProvider;
import '../../../providers/session_media_caches.dart';
import '../../voice/providers/jellyfin_credential_store.dart';
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_flags.dart';
import 'account.dart';
import 'account_index_writer.dart';
import 'account_slot.dart';
import 'account_store.dart';
import 'account_unread.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, reportFailure;

/// One account's container with the live facts the switcher shows about it.
class AccountRuntime {
  AccountRuntime(this.slot, this.container);

  final AccountSlot slot;
  final ProviderContainer container;
  AccountUnread unread = AccountUnread.none;
  bool inCall = false;
  bool signedIn = false;
  final List<void Function()> _cancels = [];

  Account? get account => slot.account;
}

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
    String Function() newDbFile = newDatabaseFile,
  }) : _newDbFile = newDbFile;

  final AccountStore store;
  final ProviderContainer Function(AccountSlot slot) createContainer;

  /// Brings a container's sync, push and notifiers up without a window.
  final RuntimeHook startServices;

  /// Re-reads the shared preferences a container cached before it was shown.
  final RuntimeHook onActivate;

  /// Restores the account's stored session into its container.
  final Future<bool> Function(AccountRuntime runtime) readSession;

  /// Ends the session on the server and clears it locally.
  final Future<void> Function(AccountRuntime runtime) signOutRuntime;

  /// Serialises index writes across browser tabs; null where one process is the whole session.
  final CrossTab? crossTab;
  final String Function() _newDbFile;

  final List<AccountRuntime> _runtimes = [];
  AccountRuntime? _active;
  AccountRuntime? _returnTo;
  AccountIndex _index = const AccountIndex();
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
    try {
      _index = await store.loadOrMigrate();
    } catch (error, stack) {
      reportFailure(LogTag.auth, 'read the saved accounts', error, stack);
      _index = const AccountIndex();
      _writer.unread = true;
    }
    final first = _active;
    final account = _index.active;
    if (first == null || account == null) return;
    first.slot.account = account;
    await readSession(first);
    _watch(first);
    for (final other in _index.accounts) {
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
    _changed();
  }

  AccountRuntime _track(AccountRuntime runtime) {
    _runtimes.add(runtime);
    return runtime;
  }

  /// A server was chosen in a container; files it, replacing an unused account.
  Account _fileServer(AccountSlot slot, Uri server) {
    final origin = originOf(server);
    final existing = _index.byOrigin(origin);
    final runtime = _runtimeOf(slot);
    final previous = slot.account;
    final fileBefore = slot.databaseFile;
    final dropsPrevious = previous != null && !(runtime?.signedIn ?? false);
    if (dropsPrevious) _index = _index.without(previous.origin);
    final account = existing ?? _newAccount(server);
    _index = _index.withAccount(account);
    if (runtime != null && existing != null) {
      // Already filed here: land on that account, not on a duplicate.
      scheduleMicrotask(() => _mergeInto(runtime, origin));
    } else {
      scheduleMicrotask(() => _watchLate(slot));
      if (runtime != null && fileBefore != account.dbFile) {
        scheduleMicrotask(() => _reopenDatabase(runtime));
      }
    }
    Account? stored;
    unawaited(
      _saveIndex((index) {
        final base = dropsPrevious ? index.without(previous.origin) : index;
        stored = base.byOrigin(origin);
        return stored == null ? base.withAccount(account) : base;
      }).then((_) => _adoptStoredFile(slot, account, stored)),
    );
    return account;
  }

  /// Another tab filed this server first: its database file stays, so every tab caches into the same one.
  void _adoptStoredFile(AccountSlot slot, Account mine, Account? stored) {
    if (_disposed || stored == null || stored.dbFile == mine.dbFile) return;
    if (slot.account != mine) return;
    slot.account = stored;
    _index = _index.withAccount(stored);
    final runtime = _runtimeOf(slot);
    if (runtime != null) _reopenDatabase(runtime);
    _changed();
  }

  /// A file name no other account already caches into.
  Account _newAccount(Uri server) {
    for (var attempt = 0; attempt < 8; attempt++) {
      final dbFile = _newDbFile();
      final taken =
          dbFile == legacyDatabaseFile ||
          _index.accounts.any((a) => a.dbFile == dbFile);
      if (!taken) return Account.forServer(server, dbFile: dbFile);
    }
    throw StateError('Could not find an unused database file name');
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
    duplicate.slot.account = null;
    final target = runtimeFor(origin);
    if (target == null) return;
    unawaited(switchTo(origin));
    _retire(duplicate);
  }

  void _watch(AccountRuntime runtime) {
    if (runtime._cancels.isNotEmpty) return;
    final container = runtime.container;
    final session = container.read(sessionProvider);
    runtime.signedIn = session.isSignedIn;
    final changes = session.changes.listen(
      (tokens) => _onSessionChange(runtime, signedIn: tokens != null),
    );
    runtime._cancels.add(changes.cancel);
    // See SessionStore.describeRejection for why a sign-out needs a reason.
    final endings = session.endings.listen(
      (reason) => AppLog.info(LogTag.auth, reason),
    );
    runtime._cancels.add(endings.cancel);
    final restoreNotes = container.listen<String?>(sessionRestoreNoteProvider, (
      _,
      note,
    ) {
      if (note != null) {
        AppLog.info(LogTag.auth, note);
      }
    });
    runtime._cancels.add(restoreNotes.close);

    final unread = container.listen<AsyncValue<AccountUnread>>(
      accountUnreadProvider,
      (_, next) {
        final value = next.valueOrNull ?? AccountUnread.none;
        if (value == runtime.unread) return;
        runtime.unread = value;
        _changed();
      },
      fireImmediately: true,
    );
    runtime._cancels.add(unread.close);

    // At once, not on the next frame: a call can start or end while the window is in the tray.
    final voice = container.listen<VoiceFlags>(
      voiceFlagsAtOnce,
      (_, next) => _onVoiceFlags(runtime, next),
      fireImmediately: true,
    );
    runtime._cancels.add(voice.close);
  }

  void _onSessionChange(AccountRuntime runtime, {required bool signedIn}) {
    runtime.signedIn = signedIn;
    if (signedIn && runtime == _pendingAdd) _returnTo = null;
    if (signedIn && runtime == _active) _persistActive(runtime);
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
  Future<void> leaveCallsOutside(ProviderContainer joining) => Future.wait([
    for (final other in _runtimes)
      if (!identical(other.container, joining) && other.inCall)
        other.container.read(voiceControllerProvider.notifier).leave(),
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
    if (previous != null) _stillMounted.add(previous.container);
    _active = next;
    try {
      if (next.slot.restoreFailed) await readSession(next);
      await onActivate(next);
      _persistActive(next);
      _changed();
    } finally {
      if (previous != null) _releaseAfterSwap(previous.container);
    }
  }

  /// Remembers [runtime] as the account in front, once it has one filed.
  void _persistActive(AccountRuntime runtime) {
    final origin = runtime.account?.origin;
    if (origin == null) return;
    _index = _index.withActive(origin);
    unawaited(_saveIndex((index) => index.withActive(origin)));
  }

  /// Mounts an empty container at onboarding; sign-in runs unchanged inside it.
  Future<void> beginAdd() async {
    final current = _active;
    if (current == null) return;
    final slot = newSlot();
    final runtime = _track(AccountRuntime(slot, createContainer(slot)));
    await startServices(runtime);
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
    if (account != null) {
      _index = _index.without(account.origin);
      await _saveIndex((index) => index.without(account.origin));
    }
    _retire(pending);
  }

  /// Ends the session on the server and, when another account remains,
  /// removes this one from the list.
  Future<void> signOut(String origin) async {
    final runtime = runtimeFor(origin);
    final account = runtime?.account;
    if (runtime == null || account == null) return;
    if (runtime.signedIn) await signOutRuntime(runtime);
    if (accounts.length <= 1) return;
    await removeAccount(origin);
  }

  /// Takes this account out of the list and forgets its session.
  Future<void> removeAccount(String origin) async {
    final runtime = runtimeFor(origin);
    final account = runtime?.account;
    if (runtime == null || account == null) return;
    final others = accounts.where((r) => r != runtime).toList();
    _index = _index.without(origin);
    final withoutRemoved = _saveIndex((index) => index.without(origin));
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
    await withoutRemoved;
    if (_active == runtime) {
      if (others.isNotEmpty) {
        await _activate(others.first);
      } else {
        await beginFresh();
      }
    }
    await clearSessionMediaCaches(runtime.container.read);
    await runtime.container.read(debugLogProvider.notifier).erase();
    _retire(runtime);
  }

  /// An empty first-run container, for when the last account is removed.
  Future<void> beginFresh() async {
    final slot = newSlot();
    final runtime = _track(AccountRuntime(slot, createContainer(slot)));
    await startServices(runtime);
    await _activate(runtime);
  }

  void _retire(AccountRuntime runtime) {
    if (!_runtimes.remove(runtime)) return;
    for (final cancel in runtime._cancels) {
      cancel();
    }
    runtime._cancels.clear();
    _closeWhenUnshown(runtime.container);
    _changed();
  }

  /// Closes after the frame that stops showing it, so no widget builds or
  /// reads from a closed container. A hidden window draws no frame, so there a
  /// container with no widgets under it is closed at once instead: waiting
  /// would keep a removed account's socket and timers alive until it is shown.
  void _closeWhenUnshown(ProviderContainer container) {
    final scheduler = SchedulerBinding.instance;
    if (!scheduler.framesEnabled && !_stillMounted.contains(container)) {
      Timer.run(container.dispose);
      return;
    }
    scheduler.addPostFrameCallback((_) => container.dispose());
    scheduler.ensureVisualUpdate();
  }

  /// Containers that were on screen and whose widgets no frame has unmounted yet.
  final Set<ProviderContainer> _stillMounted = {};

  /// Released by the first frame after the notify that swaps the tree; a
  /// frame drawn while the activation was still awaiting showed it unchanged.
  void _releaseAfterSwap(ProviderContainer container) {
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => _stillMounted.remove(container),
    );
  }

  late final AccountIndexWriter _writer = AccountIndexWriter(store, crossTab);

  Future<void> _saveIndex(AccountIndex Function(AccountIndex stored) change) =>
      _writer.save(change, known: _index);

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
    for (final r in _runtimes) {
      for (final cancel in r._cancels) {
        cancel();
      }
    }
    super.dispose();
  }

  @visibleForTesting
  String debugIndexJson() => jsonEncode(_index.toJson());

  /// Every tracked container, including an add flow's before it has a server.
  @visibleForTesting
  int get debugRuntimeCount => _runtimes.length;
}
