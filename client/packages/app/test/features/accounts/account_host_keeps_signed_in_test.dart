// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An account one tab cannot see a sign-in for is not dropped: the stored session decides, not this tab's memory.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_databases.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/platform.dart' show KeyHandle;
import 'package:slimm_platform/testing.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';
const _c = 'https://third.example';

class _LockableSessions extends InMemoryKeyStore {
  bool locked = false;

  /// Holds a session read back after it has its value.
  Completer<void>? slow;

  @override
  Future<String?> read(KeyHandle handle) async {
    if (!handle.startsWith('session:')) return super.read(handle);
    if (locked) throw StateError('locked');
    final value = await super.read(handle);
    await slow?.future;
    return value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final harnesses = <AccountHarness>[];
  late List<String> deleted;
  setUp(() => deleted = []);
  tearDown(() async {
    for (final h in harnesses) {
      await h.dispose();
    }
    harnesses.clear();
  });

  AccountHarness open(InMemoryKeyStore keys) {
    final h = AccountHarness(
      keys: keys,
      databases: (store) => AccountDatabases(
        store: store,
        generated: () async => const [],
        delete: (file) async => deleted.add(file),
      ),
    );
    harnesses.add(h);
    return h;
  }

  Future<void> choose(AccountHarness h, String server) async {
    h.host.active!.container
        .read(chosenServerProvider.notifier)
        .choose(Uri.parse(server));
    await pumpEventQueueTimes();
  }

  Future<void> signIn(AccountHarness h) async {
    h.host.active!.container
        .read(sessionProvider)
        .set(
          const api.TokenPair(
            userId: 'bob',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        );
    await pumpEventQueueTimes();
  }

  Future<Account?> saved(AccountHarness h, String server) async =>
      (await h.store.load()).byOrigin(server);

  Future<(AccountHarness, AccountHarness)> twoTabsAtSignIn() async {
    final keys = InMemoryKeyStore();
    final one = open(keys);
    await one.seed(_a, active: true);
    await one.boot();
    final two = open(keys);
    await two.boot();
    return (one, two);
  }

  test('another address keeps what a second tab signed in to', () async {
    final (one, two) = await twoTabsAtSignIn();
    await signIn(one);

    await choose(two, _b);

    expect(await saved(one, _a), isNotNull);
    expect(deleted, isEmpty);
  });

  test('a sign-in after another tab dropped the address files it', () async {
    final (one, two) = await twoTabsAtSignIn();
    final file = one.host.active!.account!.dbFile;
    await choose(two, _b);
    deleted.clear();

    await signIn(one);

    expect((await saved(one, _a))?.dbFile, file);
  });

  test('cancelling an add keeps what a second tab signed in to', () async {
    final keys = InMemoryKeyStore();
    final one = open(keys);
    await one.seed(_c, user: 'ann', active: true);
    await one.boot();
    final two = open(keys);
    await two.boot();
    await one.host.beginAdd();
    await choose(one, _b);
    await two.host.beginAdd();
    await choose(two, _b);
    await signIn(one);
    deleted.clear();

    await two.host.cancelAdd();
    await pumpEventQueueTimes();

    expect(await saved(one, _b), isNotNull);
    expect(deleted, isEmpty);
    expect(two.host.runtimeFor(_b)?.signedIn, isTrue);
  });

  test('a saved sign-in that cannot be read keeps its account', () async {
    final keys = _LockableSessions();
    final h = open(keys);
    await h.seed(_a, user: 'ann', active: true);
    keys.locked = true;
    await h.boot();

    await choose(h, _b);

    expect(await saved(h, _a), isNotNull);
    expect(await saved(h, _b), isNotNull);
    expect(deleted, isEmpty);
  });

  List<String> listed(AccountHarness h) => [
    for (final r in h.host.accounts) r.account!.origin,
  ];

  void expectOn(AccountHarness h, String server, String file) {
    final active = h.host.active!;
    expect(active.account?.origin, server);
    expect(active.slot.databaseFile, file);
  }

  test('a kept account shows up in the other tab', () async {
    final (one, two) = await twoTabsAtSignIn();
    await signIn(one);

    await choose(two, _b);

    expect(listed(two), containsAll([_a, _b]));
  });

  test('back to an address another tab signed in to lands on it', () async {
    final (one, two) = await twoTabsAtSignIn();
    final file = one.host.active!.account!.dbFile;
    await signIn(one);
    await choose(two, _b);

    await choose(two, _a);
    await signIn(two);

    expectOn(two, _a, file);
  });

  test('back to an address whose sign-in was unreadable lands on it', () async {
    final keys = _LockableSessions();
    final h = open(keys);
    final a = await h.seed(_b, user: 'ann', active: true);
    keys.locked = true;
    await h.boot();
    await choose(h, _c);
    keys.locked = false;

    await choose(h, _b);

    expectOn(h, _b, a.dbFile);
  });

  test('another address does not stop the retries for a sign-in', () async {
    final keys = _LockableSessions();
    final h = open(keys);
    await h.seed(_b, user: 'ann', active: true);
    keys.locked = true;
    await h.boot();
    await choose(h, _c);
    keys.locked = false;

    await h.host.retryRestore();
    await pumpEventQueueTimes();

    expect(h.host.runtimeFor(_b)!.signedIn, isTrue);
  });

  test('a slow read is not put into a container that moved on', () async {
    final keys = _LockableSessions();
    final h = open(keys);
    await h.seed(_b, user: 'ann', active: true);
    keys.locked = true;
    await h.boot();
    final container = h.host.active!.container;
    keys
      ..locked = false
      ..slow = Completer<void>();
    unawaited(h.host.retryRestore());
    await pumpEventQueueTimes();
    await choose(h, _c);

    keys.slow!.complete();
    await pumpEventQueueTimes();

    expect(container.read(sessionProvider).isSignedIn, isFalse);
  });

  test('adding again what a second tab signed in to takes its file', () async {
    final keys = InMemoryKeyStore();
    final one = open(keys);
    final ann = await one.seed(_a, user: 'ann', active: true);
    await one.boot();
    final two = open(keys);
    await two.boot();
    Future<void> add(AccountHarness h) async {
      await h.host.beginAdd();
      await choose(h, _b);
    }

    await add(one);
    await add(two);
    final file = one.host.active!.slot.databaseFile;
    await signIn(one);
    await two.host.cancelAdd();
    await pumpEventQueueTimes();
    await add(two);

    expectOn(two, _b, file);
    expect(file, isNot(ann.dbFile));
  });

  test('a container with no account is never on the first database', () {
    final slot = AccountSlot(
      chooseServer: (_, _) => throw StateError('unused'),
    );

    expect(slot.databaseFile, isNot(legacyDatabaseFile));
  });
}
