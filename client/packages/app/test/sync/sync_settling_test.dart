// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// While a connection is being made, reads that going live would repeat wait
/// for it, for a bounded time.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/sync/providers/sync_settling.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

final _reads = <int>[];

final _readProvider = FutureProvider<int>((ref) async {
  final resyncs = ref.watch(syncResyncProvider);
  await syncSettled(ref);
  _reads.add(resyncs);
  return resyncs;
});

/// Follows the live events, so it hears of going live without watching for it.
final _followerProvider = FutureProvider<int>((ref) async {
  followLive(ref, (_) => false);
  final resyncs = ref.read(syncResyncProvider);
  await syncSettled(ref);
  _reads.add(resyncs);
  return resyncs;
});

void _run(void Function(FakeAsync async, ProviderContainer container) body) {
  fakeAsync((async) {
    _reads.clear();
    final container = ProviderContainer(
      overrides: [
        liveEventsProvider.overrideWithValue(const Stream<Never>.empty()),
      ],
    );
    body(async, container);
    container.dispose();
    async.flushMicrotasks();
    expect(async.pendingTimers, isEmpty);
  });
}

SyncSettling _settling(ProviderContainer container) =>
    container.read(syncSettlingProvider.notifier);

void main() {
  test('a read is made at once while no connection is being made', () {
    _run((async, container) {
      container.listen(_readProvider, (_, _) {});
      async.flushMicrotasks();
      expect(_reads, [0]);
    });
  });

  test('a read that going live repeats is made once, after it', () {
    _run((async, container) {
      _settling(container).begin();
      container.listen(_readProvider, (_, _) {});
      async.elapse(const Duration(milliseconds: 500));
      expect(_reads, isEmpty);

      container.read(syncResyncProvider.notifier).state++;
      _settling(container).end();
      async.elapse(const Duration(seconds: 5));
      expect(_reads, [1]);
    });
  });

  test('a follower of the live events that waited is not left waiting', () {
    _run((async, container) {
      _settling(container).begin();
      int? answer;
      container.listen(_followerProvider, (_, _) {});
      container.read(_followerProvider.future).then((it) => answer = it);
      async.elapse(const Duration(milliseconds: 500));
      expect(_reads, isEmpty);

      container.read(syncResyncProvider.notifier).state++;
      _settling(container).end();
      async.elapse(const Duration(seconds: 5));
      expect(_reads, [1]);
      expect(answer, 1);
    });
  });

  test('a connect that fails lets the reads go', () {
    _run((async, container) {
      _settling(container).begin();
      container.listen(_readProvider, (_, _) {});
      async.elapse(const Duration(milliseconds: 500));
      _settling(container).end();
      async.flushMicrotasks();
      expect(_reads, [0]);
    });
  });

  test('a connect that takes long lets the reads go after a while', () {
    _run((async, container) {
      _settling(container).begin();
      container.listen(_readProvider, (_, _) {});
      async.elapse(syncSettleLimit - const Duration(milliseconds: 1));
      expect(_reads, isEmpty);
      async.elapse(const Duration(milliseconds: 2));
      expect(_reads, [0]);
    });
  });
}
