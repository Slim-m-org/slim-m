// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Only the sole live tab may call another run's pending sends abandoned, or
/// discard the upload sessions a dead run left on the server.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/platform.dart' show CrossTab;
import 'package:slimm_test_support/slimm_test_support.dart';

class _Kept implements UploadSessionStore {
  _Kept(this.ids);

  List<String> ids;

  @override
  Future<List<String>> read() async => ids;

  @override
  Future<void> write(List<String> ids) async => this.ids = List.of(ids);
}

/// The tabs of a browser in which [another] is open besides this one.
class _Tabs implements CrossTab {
  _Tabs({required this.another});

  final bool another;

  @override
  Future<bool> anotherTabIsOpen() async => another;

  @override
  Future<T> exclusive<T>(String name, Future<T> Function() body) => body();

  @override
  Stream<void> get storageChanges => const Stream.empty();

  @override
  Future<String?> get tabId => Future.value();
}

/// The upload sessions the store's opening discarded, from one a dead run left.
Future<List<String>> _discardedAtOpen({
  required bool sole,
  bool another = false,
}) async {
  final discarded = <String>[];
  final left = newUuidV7();
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => db),
      soleTabClaimProvider.overrideWithValue((_) async => sole),
      crossTabProvider.overrideWithValue(_Tabs(another: another)),
      apiProvider.overrideWith((ref) {
        final api = testApi((request) async {
          if (request.method == 'DELETE') discarded.add(request.url.path);
          return http.Response('', 204);
        });
        api.link.uploadLedger.persistIn(_Kept([left]));
        return api;
      }),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(db.close);
  await container.read(storeProvider.future);
  for (var turn = 0; turn < 20; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
  return discarded;
}

Future<MessageStore> _openStore({
  required bool sole,
  bool another = false,
  Duration sentAgo = Duration.zero,
  void Function(ProviderContainer container)? onContainer,
}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => db),
      soleTabClaimProvider.overrideWithValue((_) async => sole),
      crossTabProvider.overrideWithValue(_Tabs(another: another)),
    ],
  );
  onContainer?.call(container);
  addTearDown(container.dispose);
  addTearDown(db.close);
  await MessageStore(db).addPending(
    id: 'local-1',
    channelId: 'chan-1',
    authorId: 'user-1',
    content: 'in flight',
  );
  final sentAt = DateTime.now().subtract(sentAgo).millisecondsSinceEpoch;
  await db.customStatement('UPDATE messages SET created_at = $sentAt');
  return container.read(storeProvider.future);
}

/// Runs [body] with every timer of a minute or more caught instead of started.
Future<T> _catchingLongTimers<T>(
  List<_CaughtTimer> caught,
  Future<T> Function() body,
) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, wait, fire) {
      if (wait < const Duration(minutes: 1)) {
        return parent.createTimer(zone, wait, fire);
      }
      final timer = _CaughtTimer(wait, fire);
      caught.add(timer);
      return timer;
    },
  ),
);

class _CaughtTimer implements Timer {
  _CaughtTimer(this.wait, this.fire);

  final Duration wait;
  final void Function() fire;

  @override
  var isActive = true;

  @override
  void cancel() => isActive = false;

  @override
  int get tick => 0;
}

void main() {
  test(
    'a send cut off by a reload beside another tab fails once it must be over',
    () async {
      final timers = <_CaughtTimer>[];
      final store = await _catchingLongTimers(
        timers,
        () => _openStore(
          sole: true,
          another: true,
          sentAgo: const Duration(seconds: 2),
        ),
      );
      await store.addPending(
        id: 'local-2',
        channelId: 'chan-1',
        authorId: 'user-1',
        content: 'sent by this run',
      );
      expect(await store.failedMessages(), isEmpty);

      expect(timers.single.wait, const Duration(minutes: 5));
      timers.single.fire();
      await pumpEventQueue();
      final failed = await store.failedMessages();

      expect(failed.map((m) => m.id), ['local-1']);
    },
  );

  test('a store that is gone sweeps nothing later', () async {
    final timers = <_CaughtTimer>[];
    late ProviderContainer container;
    await _catchingLongTimers(
      timers,
      () => _openStore(
        sole: false,
        another: true,
        onContainer: (made) => container = made,
      ),
    );
    expect(timers.single.isActive, isTrue);
    container.dispose();
    expect(timers.single.isActive, isFalse);
  });

  test('a second tab leaves the first tab pending sends pending', () async {
    final store = await _openStore(sole: false);

    final row = (await store.watchChannel('chan-1').first).single;
    expect(row.pending, isTrue);
    expect(row.failed, isFalse);
  });

  test('only the sole tab discards the uploads a dead run left', () async {
    expect(await _discardedAtOpen(sole: false), isEmpty);
    expect(await _discardedAtOpen(sole: true), hasLength(1));
  });

  test(
    'a tab the lock was free for leaves a live tab without it alone',
    () async {
      expect(await _discardedAtOpen(sole: true, another: true), isEmpty);

      final store = await _openStore(sole: true, another: true);
      final row = (await store.watchChannel('chan-1').first).single;
      expect(row.pending, isTrue);
      expect(row.failed, isFalse);
    },
  );

  test(
    'a send too old to still be running fails even beside another tab',
    () async {
      final store = await _openStore(
        sole: false,
        another: true,
        sentAgo: const Duration(minutes: 6),
      );

      final row = (await store.watchChannel('chan-1').first).single;
      expect(row.pending, isFalse);
      expect(row.failed, isTrue);
    },
  );

  test('the sole tab still fails what a dead run left pending', () async {
    final store = await _openStore(sole: true);

    final row = (await store.watchChannel('chan-1').first).single;
    expect(row.pending, isFalse);
    expect(row.failed, isTrue);
  });
}
