// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the shell starts and stops saying it is offline: never on a slow but
/// normal start, never for time spent asleep, and afresh for each session.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/shown_sync_status.dart';
import 'package:slimm_app/src/widgets/connect_stall_watcher.dart';

import '../../support/fake_sync.dart';

class _Sync extends StubSyncController {
  _Sync(Ref ref) : super(ref, SyncStatus.offline);

  void become(SyncStatus status) => state = status;
}

api.TokenPair _pair(String user) => api.TokenPair(
  userId: user,
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 99999999999999,
);

void main() {
  late ProviderContainer container;
  late _Sync sync;

  Future<void> start(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    container = ProviderContainer(
      overrides: [
        mobileLifecycleHostProvider.overrideWithValue(true),
        sessionProvider.overrideWithValue(
          api.SessionStore(tokens: _pair('ada')),
        ),
        syncControllerProvider.overrideWith((ref) => sync = _Sync(ref)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const ConnectStallWatcher(child: SizedBox()),
      ),
    );
    sync.become(SyncStatus.connecting);
    await tester.pump();
  }

  bool says() => container.read(saysOfflineProvider);

  void lifecycle(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  void sleep(WidgetTester tester) => lifecycle(tester, const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]);

  void wake(WidgetTester tester) => lifecycle(tester, const [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);

  testWidgets('a slow start that lands in time never says it', (tester) async {
    await start(tester);
    var said = false;
    container.listen(saysOfflineProvider, (_, now) => said = said || now);
    await tester.pump(const Duration(milliseconds: 4800));
    sync.become(SyncStatus.live);
    await tester.pump(const Duration(minutes: 1));
    expect(said, isFalse);
  });

  testWidgets('a silent connect says it once, and live takes it back', (
    tester,
  ) async {
    await start(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(says(), isTrue);
    for (final status in [SyncStatus.offline, SyncStatus.connecting]) {
      sync.become(status);
      await tester.pump(const Duration(seconds: 1));
      expect(says(), isTrue);
    }
    sync.become(SyncStatus.live);
    await tester.pump();
    await tester.pump();
    expect(says(), isFalse);
  });

  testWidgets('time asleep is not waiting: a wake gets the whole patience', (
    tester,
  ) async {
    await start(tester);
    sync.become(SyncStatus.live);
    await tester.pump();
    sleep(tester);
    sync.become(SyncStatus.offline);
    await tester.pump(const Duration(minutes: 10));
    expect(says(), isFalse);
    wake(tester);
    sync.become(SyncStatus.connecting);
    await tester.pump(const Duration(seconds: 4));
    expect(says(), isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(says(), isTrue);
  });

  testWidgets('the next session waits afresh, and is told again', (
    tester,
  ) async {
    await start(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(says(), isTrue);
    container.read(sessionProvider).set(_pair('bob'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(says(), isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(says(), isTrue);
  });
}
