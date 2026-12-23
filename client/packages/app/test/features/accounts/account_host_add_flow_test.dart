// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What leaving the add flow by any route, or an account index that would not
/// read at launch, leaves behind in the stored list.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account.dart'
    show unfiledDatabaseFile;
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

const _beaTokens = api.TokenPair(
  userId: 'bea',
  accessToken: 'x',
  refreshToken: 'y',
  accessExpiresAt: 0,
);

/// Reads fail for the chosen handles until [unreadable] is cleared, writes and deletes for the [unwritable].
class _LockedKeys extends InMemoryKeyStore {
  final unreadable = <String>{};
  final unwritable = <String>{};

  @override
  Future<KeyHandle> put(String name, String secret) {
    if (unwritable.contains(name)) throw StateError('locked');
    return super.put(name, secret);
  }

  @override
  Future<void> delete(KeyHandle handle) {
    if (unwritable.contains(handle)) throw StateError('locked');
    return super.delete(handle);
  }

  @override
  Future<String?> read(KeyHandle handle) {
    if (unreadable.contains(handle)) throw StateError('locked');
    return super.read(handle);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  tearDown(() async => h.dispose());

  Future<void> chooseInAddFlow(String server) async {
    h.host.active!.container
        .read(chosenServerProvider.notifier)
        .choose(Uri.parse(server));
    await pumpEventQueueTimes();
  }

  test('a space added and signed into is the one a restart reopens', () async {
    h = AccountHarness();
    await h.seed(_a, user: 'ann', active: true);
    await h.boot();
    await h.host.beginAdd();
    await chooseInAddFlow(_b);
    h.host.active!.container.read(sessionProvider).set(_beaTokens);
    await pumpEventQueueTimes();

    expect((await h.store.load()).activeOrigin, _b);
  });

  group('switching away while a server is being added', () {
    test('drops a server that never signed in, as cancelling does', () async {
      h = AccountHarness();
      await h.seed(_a, user: 'ann', active: true);
      await h.boot();
      await h.host.beginAdd();
      await chooseInAddFlow(_b);
      expect(h.host.accounts, hasLength(2));

      await h.host.switchTo(_a);
      await pumpEventQueueTimes();

      expect(h.host.active!.account!.origin, _a);
      expect(h.host.accounts, hasLength(1));
      expect(h.host.debugRuntimeCount, 1);
      expect((await h.store.load()).byOrigin(_b), isNull);
      expect(h.host.adding, isFalse);
    });

    test('retires the empty container of a flow with no server yet', () async {
      h = AccountHarness();
      await h.seed(_a, user: 'ann', active: true);
      await h.boot();
      await h.host.beginAdd();
      expect(h.host.debugRuntimeCount, 2);

      await h.host.switchTo(_a);
      await pumpEventQueueTimes();

      expect(h.host.debugRuntimeCount, 1);
      expect(h.host.active!.account!.origin, _a);
    });

    test('keeps a server that signed in before the switch', () async {
      h = AccountHarness();
      await h.seed(_a, user: 'ann', active: true);
      await h.boot();
      await h.host.beginAdd();
      await chooseInAddFlow(_b);
      h.host.active!.container.read(sessionProvider).set(_beaTokens);
      await pumpEventQueueTimes();

      await h.host.switchTo(_a);
      await pumpEventQueueTimes();

      expect(h.host.accounts, hasLength(2));
      expect((await h.store.load()).byOrigin(_b), isNotNull);
    });

    test(
      'keeps a server added earlier whose session has since ended',
      () async {
        h = AccountHarness();
        await h.seed(_a, user: 'ann', active: true);
        await h.boot();
        await h.host.beginAdd();
        await chooseInAddFlow(_b);
        final session = h.host.active!.container.read(sessionProvider)
          ..set(_beaTokens);
        await pumpEventQueueTimes();
        expect(h.host.adding, isFalse);

        session.clear();
        await pumpEventQueueTimes();
        await h.host.switchTo(_a);
        await pumpEventQueueTimes();

        expect(h.host.accounts, hasLength(2));
        expect(h.host.runtimeFor(_b), isNotNull);
        expect((await h.store.load()).byOrigin(_b), isNotNull);
      },
    );

    test(
      'lands on a server already signed into without keeping a copy',
      () async {
        h = AccountHarness();
        await h.seed(_a, user: 'ann', active: true);
        await h.seed(_b, user: 'bea');
        await h.boot();
        await h.host.beginAdd();
        await chooseInAddFlow(_b);

        expect(h.host.active!.account!.origin, _b);
        expect(h.host.debugRuntimeCount, 2);
        expect(h.host.adding, isFalse);
      },
    );
  });

  group('an account index that would not read at launch', () {
    test('is read again and added to, never replaced', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      await h.seed(_a, user: 'ann', active: true);
      keys.unreadable.add(accountIndexHandle);
      await h.boot();
      expect(h.host.accounts, isEmpty);

      keys.unreadable.clear();
      await chooseInAddFlow(_b);

      final saved = await h.store.load();
      expect(saved.byOrigin(_a), isNotNull);
      expect(saved.byOrigin(_b), isNotNull);
    });

    test('is left alone while it still cannot be read', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      await h.seed(_a, user: 'ann', active: true);
      keys.unreadable.add(accountIndexHandle);
      await h.boot();

      await chooseInAddFlow(_b);
      keys.unreadable.clear();

      final saved = await h.store.load();
      expect(saved.byOrigin(_a), isNotNull);
      expect(saved.byOrigin(_b), isNull);
    });

    test('is read again later, and the saved sign-in comes back', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      await h.seed(_a, user: 'ann', active: true);
      keys.unreadable.add(accountIndexHandle);
      await h.boot();
      expect(h.host.active?.signedIn, isFalse);

      await h.host.retryRestore();
      expect(h.host.accounts, isEmpty);

      keys.unreadable.clear();
      await h.host.retryRestore();

      expect(h.host.active?.account?.origin, _a);
      expect(h.host.active?.signedIn, isTrue);
    });

    test('is not read again once an account was filed meanwhile', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      await h.seed(_a, user: 'ann', active: true);
      keys.unreadable.add(accountIndexHandle);
      await h.boot();
      await chooseInAddFlow(_b);
      keys.unreadable.clear();

      await h.host.retryRestore();

      expect(h.host.accounts.map((r) => r.account!.origin), [_b]);
    });

    test('brings back every account whose sign-in could not be read', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      final first = await h.seed(_a, user: 'ann', active: true);
      final second = await h.seed(_b, user: 'bea');
      keys.unreadable.addAll([first.sessionHandle, second.sessionHandle]);
      await h.boot();
      expect(h.host.accounts.where((r) => r.signedIn), isEmpty);

      keys.unreadable.clear();
      await h.host.retryRestore();
      await h.host.retryRestore();

      expect(h.host.accounts.every((r) => r.signedIn), isTrue);
    });

    test('leaves a sign-in made by hand in the meantime alone', () async {
      final keys = _LockedKeys();
      h = AccountHarness(keys: keys);
      final seeded = await h.seed(_a, user: 'old', active: true);
      keys.unreadable.add(seeded.sessionHandle);
      keys.unwritable.add(seeded.sessionHandle);
      await h.boot();
      final session = h.host.active!.container.read(sessionProvider);
      expect(session.isSignedIn, isFalse);

      session.set(_beaTokens);
      await pumpEventQueueTimes();
      keys.unreadable.clear();
      await h.host.retryRestore();

      expect(session.tokens?.userId, 'bea');
      expect(h.host.active!.slot.restoreFailed, isFalse);
    });

    test('files an account that was read late into its own database', () async {
      final keys = _LockedKeys();
      final opened = <String>[];
      h = AccountHarness(
        keys: keys,
        extraOverrides: [
          databaseProvider.overrideWith((ref) async {
            opened.add(ref.read(accountSlotProvider)!.databaseFile);
            final db = SlimmDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
        ],
      );
      final seeded = await h.seed(_b, user: 'bea', active: true);
      keys.unreadable.add(accountIndexHandle);
      await h.boot();
      final keep = h.host.active!.container.listen(databaseProvider, (_, _) {});
      addTearDown(keep.close);
      await pumpEventQueueTimes();
      expect(opened, [unfiledDatabaseFile]);

      keys.unreadable.clear();
      await h.host.retryRestore();
      await pumpEventQueueTimes();

      expect(opened.last, seeded.dbFile);
    });
  });
}
