// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a device tells the server it has open: only channels shown in a
/// focused window, refreshed while they stay open, and cleared the moment
/// nothing is in front of the user.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/channels/providers/mounted_channels.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/viewing_reporter.dart';

import '../../support/fake_sync.dart';
import '../../support/window_lifecycle.dart';

class _RecordingSync extends NoopSyncController {
  _RecordingSync(super.ref);

  final viewed = <Set<String>>[];

  @override
  void notifyViewing(
    Iterable<String> channelIds, {
    bool active = false,
    bool elsewhere = false,
  }) => viewed.add(channelIds.toSet());
}

void main() {
  late ProviderContainer container;
  late List<Set<String>> sent;
  late List<bool> actives;
  late List<bool> elsewheres;
  late ViewingReporter reporter;
  late AppLifecycleNotifier window;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    window = windowIn(AppLifecycleState.resumed);
    container = ProviderContainer(overrides: [windowLifecycle(window)]);
    sent = [];
    actives = [];
    elsewheres = [];
    reporter = container.read(
      Provider((ref) {
        return ViewingReporter(
          ref,
          send: (channels, active, elsewhere) {
            sent.add(channels);
            actives.add(active);
            elsewheres.add(elsewhere);
          },
          interval: const Duration(seconds: 30),
        );
      }),
    );
  });
  tearDown(() {
    reporter.dispose();
    container.dispose();
  });

  test('opening a channel reports it, and closing it reports nothing', () {
    final mounted = container.read(mountedChannelsProvider);
    mounted.register('c1');
    expect(sent, [
      {'c1'},
    ]);
    mounted.unregister('c1');
    expect(sent.last, isEmpty);
  });

  test('a window without focus reports nothing even with a channel open', () {
    final mounted = container.read(mountedChannelsProvider)..register('c1');
    window.setFocused(false);
    reporter.refresh();
    expect(sent.last, isEmpty, reason: 'other devices must still be pushed to');
    mounted.unregister('c1');
  });

  test('an open channel is re-reported inside the server lapse', () {
    fakeAsync((async) {
      container.read(mountedChannelsProvider).register('c1');
      sent.clear();
      async.elapse(const Duration(seconds: 61));
      expect(sent, [
        {'c1'},
        {'c1'},
      ]);
    });
  });

  test('a device that never opened anything stays silent', () {
    reporter.refresh();
    expect(sent, isEmpty);
  });

  test(
    'input marks the device active even with no channel open, until the window lapses',
    () {
      fakeAsync((async) {
        reporter.noteInput();
        expect(sent.last, isEmpty);
        expect(actives.last, isTrue, reason: 'a settings screen still counts');
        async.elapse(const Duration(seconds: 61));
        expect(actives.last, isTrue, reason: 're-sent inside the server lapse');
        async.elapse(activeInputWindow);
        expect(actives.last, isFalse, reason: 'walking away restores push');
        final count = sent.length;
        async.elapse(const Duration(minutes: 5));
        expect(sent.length, count, reason: 'an idle device goes quiet again');
      });
    },
  );

  test('input in an unfocused window is not activity', () {
    window.setFocused(false);
    reporter.noteInput();
    expect(actives, isNot(contains(true)));
  });

  test('a focused window with a channel open but no input is not active', () {
    container.read(mountedChannelsProvider).register('c1');
    expect(actives.last, isFalse);
  });

  test('an account out of view reports nothing and ignores input', () {
    container.read(accountActiveProvider.notifier).state = false;
    container.read(mountedChannelsProvider).register('c1');
    reporter.noteInput();
    expect(sent, isEmpty);
    expect(actives, isEmpty);
  });

  test('deactivating sends one empty report and stops the timer', () {
    fakeAsync((async) {
      container.read(mountedChannelsProvider).register('c1');
      reporter.noteInput();
      sent.clear();
      container.read(accountActiveProvider.notifier).state = false;
      reporter.refresh();
      expect(sent, [isEmpty]);
      expect(actives.last, isFalse);
      async.elapse(const Duration(minutes: 5));
      expect(
        sent,
        hasLength(1),
        reason: 'no timer runs for a Space out of view',
      );
    });
  });

  group('another Space on screen', () {
    void leaveFor(bool other) {
      container.read(accountActiveProvider.notifier).state = !other;
      container.read(otherSpaceOnScreenProvider.notifier).state = other;
      reporter.refresh();
    }

    test('is said once, though nothing is open, and taken back once', () {
      fakeAsync((async) {
        leaveFor(true);
        reporter.refresh();
        async.elapse(const Duration(minutes: 5));
        expect(elsewheres, [true], reason: 'it holds until the next report');
        leaveFor(false);
        reporter.refresh();
        expect(elsewheres, [true, false]);
      });
    });

    test('is said again to a new connection, which knows nothing', () {
      leaveFor(true);
      reporter.connected();
      expect(elsewheres, [true, true]);
    });

    test(
      'is never said by the Space on screen, whatever the host last said',
      () {
        container.read(otherSpaceOnScreenProvider.notifier).state = true;
        container.read(mountedChannelsProvider).register('c1');
        expect(elsewheres, [false]);
        expect(reporter.elsewhere(), isFalse);
      },
    );
  });

  test('constant pointer input creates no timers', () {
    fakeAsync((async) {
      reporter.noteInput();
      final pending = (async.nonPeriodicTimerCount + async.periodicTimerCount);
      for (var i = 0; i < 100; i++) {
        reporter.noteInput();
      }
      expect((async.nonPeriodicTimerCount + async.periodicTimerCount), pending);
    });
  });

  test('the global input hooks are registered once for many reporters', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final input = ViewingInput.instance;
    final base = input.reporterCount;
    final second = ProviderContainer();
    addTearDown(second.dispose);
    final extra = second.read(
      Provider((ref) => ViewingReporter(ref, send: (_, _, _) {})),
    );
    input.add(extra);
    expect(input.reporterCount, base + 1);
    input.remove(extra);
    expect(input.reporterCount, base);
  });

  test('a provider-owned reporter disposes with its closing container', () {
    final closing = ProviderContainer();
    closing.read(
      Provider((ref) {
        final owned = ViewingReporter(ref, send: (_, _, _) {});
        ref.onDispose(owned.dispose);
        return owned;
      }),
    );

    closing.dispose();
  });

  testWidgets('a window that loses focus stops reporting before the next '
      'frame', (tester) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final scoped = ProviderContainer(
      overrides: [syncControllerProvider.overrideWith(_RecordingSync.new)],
    );
    addTearDown(scoped.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: scoped, child: const SizedBox()),
    );
    scoped.read(viewingReporterProvider);
    final sync = scoped.read(syncControllerProvider.notifier) as _RecordingSync;
    scoped.read(mountedChannelsProvider).register('c1');
    expect(sync.viewed.last, {'c1'});

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);

    expect(sync.viewed.last, isEmpty, reason: 'a hidden window draws no frame');
    await tester.pumpWidget(const SizedBox());
  });
}
