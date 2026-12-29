// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An install from before accounts had owners keeps its database, its key and its draft after the update.
library;

import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_databases.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_restore.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/features/auth/providers/database_key_store.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' show databaseReleased;
import 'package:slimm_platform/platform.dart' show KeyHandle;
import 'package:slimm_platform/testing.dart';
import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import 'account_host_harness.dart' show sessionJson, pumpEventQueueTimes;

const _s = 'https://old.example';

class _Keys extends InMemoryKeyStore {
  bool Function(KeyHandle h) broken = (_) => false;
  @override
  Future<String?> read(KeyHandle h) {
    if (broken(h)) throw StateError('locked');
    return super.read(h);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late _Keys keys;
  late AccountHost host;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('old-install');
    const ch = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (_) async => dir.path);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, null),
    );
    keys = _Keys();
  });
  tearDown(() => dir.delete(recursive: true));

  ProviderContainer container(AccountSlot slot, [AccountHost? h]) =>
      ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(keys),
          accountSlotProvider.overrideWithValue(slot),
          accountHostProvider.overrideWith((ref) => h ?? host),
          liveEventsProvider.overrideWithValue(const Stream.empty()),
          syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
          voiceControllerProvider.overrideWith(
            (ref) => FakeVoiceController(ref),
          ),
        ],
      );

  AccountHost launch() {
    final store = AccountStore(keys);
    return host = AccountHost(
      store: store,
      databases: AccountDatabases(store: store),
      createContainer: container,
      startServices: (_) async {},
      onActivate: (_) async {},
      readSession: (r) => restoreAccountSession(store, r),
      signOutRuntime: (r, {deleteTrial = false}) async {
        r.container.read(sessionProvider).clear();
        return true;
      },
    );
  }

  /// What the old version left: a draft in slimm.sqlite, and no owner written.
  Future<String> oldInstall({required bool index}) async {
    final account = Account.forServer(
      Uri.parse(_s),
      dbFile: legacyDatabaseFile,
    );
    launch();
    final c = container(
      AccountSlot(account: account, chooseServer: (_, _) => account),
    );
    final db = await c.read(databaseProvider.future);
    await (await c.read(
      storeProvider.future,
    )).saveDraft('c1', 'my words', now: 1);
    await db.customStatement('DELETE FROM store_owners');
    c.dispose();
    await databaseReleased(legacyDatabaseFile);
    if (index) {
      await AccountStore(
        keys,
      ).save(AccountIndex(accounts: [account], activeOrigin: account.origin));
      await AccountStore(keys).writeSession(account, sessionJson('ann'));
    } else {
      await keys.put(serverUrlHandle, _s);
      await keys.put(sessionTokenHandle, sessionJson('ann'));
    }
    return (await keys.read(databaseKeyHandle))!;
  }

  Future<void> quit() async {
    for (final runtime in List.of(host.accounts)) {
      runtime.container.dispose();
    }
    host.dispose();
    await databaseReleased(legacyDatabaseFile);
  }

  Future<void> expectAllThere(String key) async {
    final r = host.active!;
    final store = await r.container.read(storeProvider.future);
    final drafts = await store.drafts();
    expect(r.slot.databaseFile, legacyDatabaseFile);
    expect('$drafts', contains('my words'));
    expect(await keys.read(databaseKeyHandle), key);
    await quit();
  }

  for (final index in [true, false]) {
    for (final early in [false, true]) {
      test('index=$index, database opened before the start: $early', () async {
        final key = await oldInstall(index: index);
        final h = launch();
        final c = h.createFirst();
        if (early) {
          c.listen(storeProvider, (_, _) {});
          await c.read(storeProvider.future);
        }
        await h.start();
        await pumpEventQueueTimes();
        await expectAllThere(key);
      });
      test('index=$index unreadable first, whole store: $early', () async {
        final key = await oldInstall(index: index);
        keys.broken = early ? (_) => true : (h) => h == accountIndexHandle;
        final h = launch();
        final c = h.createFirst();
        c.listen(storeProvider, (_, _) {});
        await h.start();
        await pumpEventQueueTimes();
        keys.broken = (_) => false;
        await h.retryRestore();
        await pumpEventQueueTimes();
        await expectAllThere(key);
      });
    }
    test('index=$index unreadable, ann signs in by hand meanwhile', () async {
      final key = await oldInstall(index: index);
      keys.broken = (h) => h == accountIndexHandle;
      final h = launch();
      final c = h.createFirst();
      c.listen(storeProvider, (_, _) {});
      await h.start();
      c.read(chosenServerProvider.notifier).choose(Uri.parse(_s));
      await pumpEventQueueTimes();
      c
          .read(sessionProvider)
          .set(
            const api.TokenPair(
              userId: 'ann',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 0,
            ),
          );
      await pumpEventQueueTimes();
      await (await c.read(
        storeProvider.future,
      )).saveDraft('c2', 'newer', now: 2);
      keys.broken = (_) => false;
      await h.retryRestore();
      await pumpEventQueueTimes();
      await quit();
      final again = launch();
      again.createFirst();
      await again.start();
      await pumpEventQueueTimes();
      await expectAllThere(key);
    });
  }
  test('the session is unreadable, then readable', () async {
    final key = await oldInstall(index: true);
    keys.broken = (h) => h.startsWith('session:');
    final h = launch();
    h.createFirst().listen(storeProvider, (_, _) {});
    await h.start();
    keys.broken = (_) => false;
    await h.retryRestore();
    await pumpEventQueueTimes();
    await expectAllThere(key);
  });
}
