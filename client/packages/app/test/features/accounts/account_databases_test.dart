// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A removed account's database is deleted, and nothing that could still be somebody's is.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_databases.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';
const _c = 'https://third.example';

class _LockedKeys extends InMemoryKeyStore {
  @override
  Future<String?> read(KeyHandle handle) => throw StateError('locked');
}

class _RecordingTabs implements CrossTab {
  final locks = <String>[];

  @override
  Future<T> exclusive<T>(String name, Future<T> Function() body) {
    locks.add(name);
    return body();
  }

  @override
  Stream<void> get storageChanges => const Stream.empty();

  @override
  Future<bool> anotherTabIsOpen() async => false;

  @override
  Future<String?> get tabId => Future.value();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final gone = newDatabaseFile();
  final live = newDatabaseFile();
  late List<String> deleted;
  setUp(() => deleted = []);

  AccountDatabases over(
    KeyStore keys, {
    List<String> onDisk = const [],
    CrossTab? tabs,
  }) => AccountDatabases(
    store: AccountStore(keys),
    crossTab: tabs,
    generated: () async => onDisk,
    delete: (file) async => deleted.add(file),
  );

  Future<InMemoryKeyStore> listing(String index) async {
    final keys = InMemoryKeyStore();
    await keys.put(accountIndexHandle, index);
    return keys;
  }

  String row(String file) =>
      '{"origin":"$_a","serverUrl":"$_a","dbFile":"$file"}';

  test('the name a new account gets is one a sweep recognises', () {
    expect(isGeneratedDatabaseFile(newDatabaseFile()), isTrue);
    expect(isGeneratedDatabaseFile(legacyDatabaseFile), isFalse);
  });

  group('the sweep', () {
    test(
      'deletes only what no account is filed under, under the lock',
      () async {
        final tabs = _RecordingTabs();
        final keys = await listing('{"accounts":[${row(live)}]}');
        await over(keys, onDisk: [live, gone], tabs: tabs).sweep(() => {});
        expect(deleted, [gone]);
        expect(tabs.locks.toSet(), {accountIndexLock});
      },
    );

    test('leaves a file this run has an account on', () async {
      final keys = await listing('{"accounts":[${row(live)}]}');
      await over(keys, onDisk: [gone]).sweep(() => {gone});
      expect(deleted, isEmpty);
    });

    for (final (why, index) in [
      ('does not parse', '{"accounts":[${row(live)}'),
      ('has a row that names no file', '{"accounts":[${row(live)},{"x":1}]}'),
      ('has no account list', '{"active":null}'),
      ('is empty', '{"accounts":[]}'),
    ]) {
      test('deletes nothing when the saved list $why', () async {
        await over(await listing(index), onDisk: [gone]).sweep(() => {});
        expect(deleted, isEmpty);
      });
    }

    test(
      'deletes nothing when there is no saved list or no reading it',
      () async {
        await over(InMemoryKeyStore(), onDisk: [gone]).sweep(() => {});
        await over(_LockedKeys(), onDisk: [gone]).sweep(() => {});
        expect(deleted, isEmpty);
      },
    );
  });

  test('a list that still names the file keeps it', () async {
    final keys = await listing('{"accounts":[${row(gone)}]}');
    await over(keys).forget(gone, () => {});
    expect(deleted, isEmpty);
  });

  testWidgets('a delete that hangs does not keep the lock', (tester) async {
    final keys = await listing('{"accounts":[${row(live)}]}');
    var done = false;
    unawaited(
      AccountDatabases(
        store: AccountStore(keys),
        crossTab: _RecordingTabs(),
        generated: () async => const [],
        delete: (_) => Completer<void>().future,
      ).forget(gone, () => {}).then((_) => done = true),
    );

    await tester.pump(const Duration(seconds: 30));

    expect(done, isTrue);
  });

  group('leaving an account', () {
    late AccountHarness h;

    Future<void> boot(WidgetTester tester) async {
      h = AccountHarness(
        databases: (store) => AccountDatabases(
          store: store,
          generated: () async => const [],
          delete: (file) async => deleted.add(file),
        ),
      );
      await tester.runAsync(() async {
        await h.seed(_a, user: 'ann', active: true);
        await h.seed(_b, user: 'bea');
        await h.boot();
      });
      addTearDown(() => tester.runAsync(h.dispose));
      await tester.pumpWidget(const SizedBox());
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(pumpEventQueueTimes);
        await tester.pump();
      }
    }

    Future<void> choose(WidgetTester tester, String server) async {
      await tester.runAsync(() async {
        h.host.active!.container
            .read(chosenServerProvider.notifier)
            .choose(Uri.parse(server));
        await pumpEventQueueTimes();
      });
      await settle(tester);
    }

    testWidgets('by signing out deletes its database once it has closed', (
      tester,
    ) async {
      await boot(tester);
      final file = h.host.runtimeFor(_b)!.account!.dbFile;
      late final DatabaseHold hold;
      await tester.runAsync(() async {
        hold = holdDatabase(file, claim: (_) async => () async {});
        await hold.ready;
      });

      await tester.runAsync(() => h.host.signOut(_b));
      await settle(tester);
      expect(deleted, isEmpty, reason: 'its database is still closing');

      await tester.runAsync(hold.release);
      await settle(tester);
      expect(deleted, [file]);
    });

    testWidgets('that was never signed into deletes the new file only', (
      tester,
    ) async {
      await boot(tester);
      final kept = {for (final r in h.host.accounts) r.account!.dbFile};
      await tester.runAsync(h.host.beginAdd);
      await choose(tester, _c);
      final file = h.host.runtimeFor(_c)!.account!.dbFile;

      await tester.runAsync(h.host.cancelAdd);
      await settle(tester);

      expect(deleted, [file]);
      expect(kept, isNot(contains(file)));
    });

    testWidgets('for another address deletes the first one\'s file', (
      tester,
    ) async {
      await boot(tester);
      await tester.runAsync(h.host.beginAdd);
      await choose(tester, _c);
      final file = h.host.runtimeFor(_c)!.account!.dbFile;

      await choose(tester, 'https://fourth.example');

      expect(deleted, [file]);
    });
  });

  test('a real database is deleted after its container closed it', () async {
    final dir = await Directory.systemTemp.createTemp('slimm-account-db');
    addTearDown(() => dir.delete(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final keys = await listing('{"accounts":[${row(live)}]}');
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(keys),
        accountSlotProvider.overrideWithValue(
          AccountSlot(
            account: Account.forServer(Uri.parse(_b), dbFile: gone),
            chooseServer: (_, _) => throw StateError('unused'),
          ),
        ),
      ],
    );
    final db = await container.read(databaseProvider.future);
    await MessageStore(db).saveDraft('c1', 'words', now: 1);
    expect(File('${dir.path}/$gone').existsSync(), isTrue);

    final forgotten = AccountDatabases(
      store: AccountStore(keys),
    ).forget(gone, () => {});
    await pumpEventQueue();
    expect(File('${dir.path}/$gone').existsSync(), isTrue);
    container.dispose();
    await forgotten;

    expect([for (final f in dir.listSync()) f.uri.pathSegments.last], isEmpty);
  });
}
