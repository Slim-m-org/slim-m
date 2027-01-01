// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps this device's list of Spaces and the locked one in the official Space the same (decision 0174).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart';

import 'space_list_departures.dart';
import 'space_list_host.dart';
import 'space_list_ledger.dart';
import 'space_list_lock.dart';
import 'space_list_records.dart';
import 'space_list_state.dart';

export 'space_list_host.dart';

class SpaceListKeeper extends ChangeNotifier {
  SpaceListKeeper({
    required this.store,
    required this.host,
    SpaceListKeyMaker makeKey = makeSpaceListKey,
    DateTime Function() now = DateTime.now,
  }) : _locksmith = SpaceListLocksmith(makeKey),
       _ledger = SpaceListLedger(host, now);

  final SpaceListStore store;
  final SpaceListHost host;
  final SpaceListLocksmith _locksmith;
  final SpaceListLedger _ledger;
  late final _departures = SpaceListDepartures(
    host,
    saved: () => _saved,
    signedOut: (space) => _run(() => _save(_ledger.signedOutOf(_saved, space))),
    changed: _changed,
  );

  static const _writeAttempts = 4;

  SavedSpaceList get saved => _saved;
  SavedSpaceList _saved = const SavedSpaceList();

  SpaceListProblem? get problem => _problem;
  SpaceListProblem? _problem;

  /// Whether a list was found that this device does not follow yet; see [answer].
  bool get asks => _found != null && _found?.userId == host.account()?.userId;
  FoundSpaceList? _found;

  /// Whether a key is being made right now, which takes a second in a browser.
  bool get working => _working > 0;
  int _working = 0;

  Future<void> _queue = Future.value();

  /// A sync that has not started yet.
  Future<void>? _waitingSync;

  /// The first news of the accounts is also when the key store is known to be readable.
  bool _started = false;
  bool _disposed = false;

  /// The Spaces to offer here that no account on this device stands for.
  List<ListedSpace> get offered => _notHere(
    listed.where((s) => !_saved.hidden.contains(spaceKeyOf(s.origin))),
  );

  /// Signed out here because another device removed them; the note stays until it is taken away.
  List<ListedSpace> get signedOutElsewhere => _notHere(
    _saved.signedOut.values.where(
      (s) => _saved.records.of(s.origin)?.state != SpaceRecordState.listed,
    ),
  );

  List<ListedSpace> _notHere(Iterable<ListedSpace> spaces) {
    final here = {for (final space in host.spaces()) space.origin};
    return [
      for (final space in spaces)
        if (!here.contains(space.origin) &&
            !_departures.going.contains(space.origin))
          space,
    ];
  }

  /// Every Space on the list, by name. The official one is never on it.
  List<ListedSpace> get listed => [
    for (final record in _saved.records.byKey.values)
      if (record.space case final space? when !host.isOfficial(space.origin))
        space,
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// The Spaces signed in to here that can be on the list; what a server has not said yet comes from the list.
  List<ListedSpace> get signedInHere => [
    for (final space in host.spaces())
      if (space.signedIn && !space.trial && !host.isOfficial(space.origin))
        if (space.known)
          space.listed
        else
          ?_saved.records.of(space.origin)?.space,
  ];

  bool leftOut(String origin) =>
      _saved.records.of(origin)?.state == SpaceRecordState.leftOut;

  /// One at a time, each on what the key store holds, as another browser tab may have written it.
  Future<T> _run<T>(Future<T> Function() step) {
    final done = _queue.then(
      (_) => host.logged(() async {
        _saved = await store.load();
        try {
          return await step();
        } finally {
          _changed();
        }
      }),
    );
    _queue = done.then((_) {}, onError: (_, _) {});
    return done;
  }

  /// [_run], then the sign-outs it calls for: those run outside the queue, as leaving a Space asks this keeper too.
  Future<T> _runThenLeave<T>(Future<T> Function() step) async {
    final answer = await _run(step);
    await _departures.leave();
    return answer;
  }

  Future<void> _save(SavedSpaceList next) async {
    _saved = next;
    await store.save(next);
  }

  Future<T> _whileWorking<T>(Future<T> Function() step) async {
    _working++;
    _changed();
    try {
      return await step();
    } finally {
      _working--;
    }
  }

  /// Switches the list on for whoever is signed in to the official Space, checked with their [password].
  ///
  /// False when a list is there that this password does not open; [startOver] writes over it.
  /// A refusal by the server is the caller's to explain.
  Future<bool> turnOn(
    String password, {
    bool startOver = false,
  }) => _runThenLeave(() async {
    final account = host.account();
    if (account == null) throw StateError('not signed in there');
    bool opened;
    try {
      opened = await _start(account, password, startOver: startOver);
    } on ConflictException {
      // Written between the read and the write, or this very write sent twice: it is there to open now.
      opened = await _start(account, password, startOver: false);
    }
    if (opened) await _sync();
    return opened;
  });

  Future<bool> _start(
    OfficialAccount account,
    String password, {
    required bool startOver,
  }) async {
    final OfficialAccount(:api, :userId) = account;
    final found = await api.openSpaceList(password: password);
    if (found != null && !startOver) {
      final (key, opened) = await _locksmith.tryOpen(
        userId,
        password,
        found.sealed,
      );
      if (opened == null) return false;
      await _follow(userId, key, opened);
      return true;
    }
    final key = await _locksmith.freshKey(userId, password);
    final next = _ledger.following(
      _saved,
      userId: userId,
      key: key,
      found: const SpaceRecords(),
    );
    await api.putSpaceList(
      await lockSpaceList(next.records, key, userId: userId),
      proof: key.proof,
      replaces: found?.revision,
      password: password,
    );
    _found = null;
    await _save(next);
    return true;
  }

  Future<void> _follow(String userId, SpaceListKey key, SpaceRecords found) {
    _found = null;
    return _save(
      _ledger.following(_saved, userId: userId, key: key, found: found),
    );
  }

  /// Deletes the list in the official Space; the Spaces shown here stay.
  Future<void> turnOff() => _run(() async {
    final account = host.account();
    if (account == null) throw StateError('not signed in there');
    try {
      await account.api.deleteSpaceList();
    } on NotFoundException catch (e, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Lists are not kept there any more, so none is left to delete',
        e,
        stack,
      );
    }
    if (_saved.on && _saved.userId == account.userId) await _switchedOff();
  });

  Future<void> _switchedOff() async {
    _problem = null;
    await _save(_ledger.switchedOff(_saved));
  }

  /// Somebody just signed in to [space], so what was said about it here before no longer holds.
  Future<void> spaceSignedIn(ListedSpace space) => _runThenLeave(() async {
    await _save(_ledger.cameBack(_saved, space));
    await _sync();
  });

  /// Somebody just signed in to the official Space, the one moment another device can open the list.
  ///
  /// A device that did not follow the list yet only [asks].
  Future<void> officialSignedIn(ListedSpace space, String password) =>
      _runThenLeave(() async {
        final account = host.account();
        if (account == null) return;
        if (_saved.userId != null && _saved.userId != account.userId) {
          await _save(_saved.forgotten);
        }
        await _save(_ledger.cameBack(_saved, space));
        try {
          if (_saved.on) {
            await _whileWorking(() => _openAgain(account, password));
          } else if (!_saved.declined.contains(
            _ledger.declinedKey(account.userId),
          )) {
            await _whileWorking(() => _look(account, password));
          }
        } on NotFoundException {
          if (_saved.on) _problem = SpaceListProblem.notKept;
          return;
        } on ApiException catch (error, stack) {
          _missed('open the list of Spaces', error, stack);
        } on SpaceListTooNew {
          _problem = SpaceListProblem.tooNew;
        }
        await _sync();
      });

  /// Has something to ask when there is a list this [password] opens, and nothing otherwise.
  Future<void> _look(OfficialAccount account, String password) async {
    final OfficialAccount(:api, :userId) = account;
    if (!await api.keepsSpaceList()) return;
    final found = await api.openSpaceList(password: password);
    if (found == null) return;
    final (key, opened) = await _locksmith.tryOpen(
      userId,
      password,
      found.sealed,
    );
    if (opened == null) return;
    _found = FoundSpaceList(userId, key, opened);
  }

  Future<void> _openAgain(OfficialAccount account, String password) async {
    final OfficialAccount(:api, :userId) = account;
    final found = await api.openSpaceList(password: password);
    if (found == null) return;
    final (key, opened) = await _locksmith.tryOpen(
      userId,
      password,
      found.sealed,
    );
    if (opened != null) return _follow(userId, key, opened);
    // The password was reset: what this device could open before is locked again with the new one.
    final fresh = await _locksmith.freshKey(userId, password);
    await _save(_saved.copyWith(keys: [fresh, ..._saved.keys]));
  }

  /// The person's answer where this one [asks]. A no stands on this device until they switch the list on.
  Future<void> answer({required bool show}) => _runThenLeave(() async {
    final found = asks ? _found : null;
    _found = null;
    if (found == null || _saved.on) return;
    final FoundSpaceList(:userId, :key, :records) = found;
    if (!show) {
      final declined = {..._saved.declined, _ledger.declinedKey(userId)};
      return _save(_saved.copyWith(declined: declined));
    }
    await _follow(userId, key, records);
    await _sync();
  });

  /// The password in the official Space was changed on this device, so the list is locked again with it.
  ///
  /// Without a key that opens it, as in a browser after a reload, the old password does that first.
  Future<void> passwordChanged({
    required String current,
    required String next,
  }) => _runThenLeave(() async {
    final account = host.account();
    if (account == null) return;
    final follows = _saved.on && _saved.userId == account.userId;
    if (follows && _saved.keys.isNotEmpty) {
      final fresh = await _whileWorking(
        () => _locksmith.freshKey(account.userId, next),
      );
      await _save(_saved.copyWith(keys: [fresh, _saved.keys.first]));
      await _sync();
      if (_problem != SpaceListProblem.notOpen) return;
    }
    try {
      await _whileWorking(
        () => _lockAnew(account, current, next, follows: follows),
      );
    } on NotFoundException {
      return;
    } on ApiException catch (error, stack) {
      _missed('lock the list of Spaces again', error, stack);
    } on SpaceListTooNew {
      _problem = SpaceListProblem.tooNew;
    }
  });

  /// A device that does not follow the list keeps nothing of it here, and the question may still come.
  Future<void> _lockAnew(
    OfficialAccount account,
    String current,
    String next, {
    required bool follows,
  }) async {
    final OfficialAccount(:api, :userId) = account;
    if (!await api.keepsSpaceList()) return;
    final found = await api.openSpaceList(password: next);
    if (found == null) return;
    final (_, opened) = await _locksmith.tryOpen(userId, current, found.sealed);
    if (opened == null) return;
    final fresh = await _locksmith.freshKey(userId, next);
    await api.putSpaceList(
      await lockSpaceList(opened, fresh, userId: userId),
      proof: fresh.proof,
      replaces: found.revision,
    );
    if (follows) {
      await _follow(userId, fresh, opened);
      await _sync();
    } else if (_found?.userId == userId) {
      _found = FoundSpaceList(userId, fresh, opened);
    }
  }

  /// Somebody signed out of the official Space for good, so a borrowed computer keeps nothing of their list.
  Future<void> personLeft(String? userId) => _run(() async {
    if (userId == null || userId == _found?.userId) _found = null;
    if (_saved.userId == null) return;
    if (userId != null && userId != _saved.userId) return;
    _problem = null;
    await _save(_saved.forgotten);
  });

  /// Takes a Space off this device or [everywhere], after [signOut] when an account stands for it.
  Future<bool> remove(
    String origin, {
    required bool everywhere,
    Future<bool> Function()? signOut,
  }) async {
    _departures.going.add(origin);
    _changed();
    try {
      if (signOut != null && !await signOut()) return false;
      await _run(
        () => _save(_ledger.removed(_saved, origin, everywhere: everywhere)),
      );
      if (everywhere) await sync();
      return true;
    } finally {
      _departures.going.remove(origin);
      _changed();
    }
  }

  /// Leaves one Space off the list on every device, or puts it back.
  Future<void> setLeftOut(ListedSpace space, {required bool leftOut}) =>
      _runThenLeave(() async {
        await _save(_ledger.leftOut(_saved, space, leftOut: leftOut));
        _changed();
        await _sync();
      });

  /// The accounts here changed in some way; asks the server only when the list has to follow.
  void spacesChanged() {
    if (_disposed) return;
    if (!_started) {
      _started = true;
      unawaited(sync());
      return;
    }
    _changed();
    if (!_saved.on) return;
    if (_departures.waits) unawaited(_departures.leave());
    final next = _ledger.observed(_saved);
    if (next.records != _saved.records || !mapEquals(next.said, _saved.said)) {
      unawaited(sync());
    }
  }

  /// Reads the stored list again and writes what it lacks. Asked for twice while one waits, it runs once.
  Future<void> sync() {
    if (_disposed) return Future.value();
    return _waitingSync ??= _runThenLeave(() {
      _waitingSync = null;
      return _sync();
    });
  }

  Future<void> _sync() async {
    if (!_saved.on) return;
    final account = host.account();
    if (account == null || account.userId != _saved.userId) return;
    try {
      _problem = await _exchange(account);
    } on NotFoundException {
      _problem = SpaceListProblem.notKept;
    } on ApiException catch (error, stack) {
      _missed('update the list of Spaces', error, stack);
    } on SpaceListTooNew {
      _problem = SpaceListProblem.tooNew;
    } on SpaceListTooBig {
      _problem = SpaceListProblem.tooBig;
    } on FormatException catch (error, stack) {
      _problem = SpaceListProblem.notOpen;
      AppLog.swallowed(
        LogTag.auth,
        'The stored list of Spaces is damaged',
        error,
        stack,
      );
    }
  }

  void _missed(String what, Object error, StackTrace stack) {
    _problem = SpaceListProblem.notReached;
    AppLog.swallowed(LogTag.auth, 'Could not $what', error, stack);
  }

  Future<SpaceListProblem?> _exchange(OfficialAccount account) async {
    final OfficialAccount(:api, :userId) = account;
    for (var attempt = 0; attempt < _writeAttempts; attempt++) {
      final (stored, key) = await _readStored(api);
      if (key == null) return SpaceListProblem.notOpen;
      if (stored == null) {
        await _switchedOff();
        return null;
      }
      final opened = await openSpaceList(stored.sealed, key, userId: userId);
      if (opened == null) return SpaceListProblem.notOpen;
      final found = _ledger.believable(opened);
      final next = _ledger.observed(
        _saved.copyWith(records: found.mergedWith(_saved.records)),
      );
      final merged = next.records;
      await _save(next);
      // What was not believed is not written over by itself, or its device would write it back.
      final aside = opened.byKey.keys.toSet().difference(
        found.byKey.keys.toSet(),
      );
      final first = _saved.keys.first;
      if (!_saved.unwritten &&
          merged.sameExcept(aside, found) &&
          listEquals(first.salt, key.salt)) {
        return null;
      }
      final sealed = await lockSpaceList(merged, first, userId: userId);
      try {
        await api.putSpaceList(
          sealed,
          proof: first.proof,
          replaces: stored.revision,
        );
        await _save(_saved.copyWith(keys: [first], unwritten: false));
        return null;
      } on ConflictException {
        continue;
      }
    }
    return SpaceListProblem.notReached;
  }

  /// The stored list, null when it was deleted, and the key that reads it, null when none here does.
  Future<(SealedSpaceList?, SpaceListKey?)> _readStored(SlimmApi api) async {
    for (final key in _saved.keys) {
      try {
        return (await api.openSpaceList(proof: key.proof), key);
      } on ForbiddenException {
        continue;
      }
    }
    return (null, null);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _departures.dispose();
    super.dispose();
  }
}
