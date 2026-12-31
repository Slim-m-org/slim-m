// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app's accounts with a keeper over them: signed in to First, the official
/// Space here, and to Second, with Games on the list from another device.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/widgets/account_switcher.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_lock.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_state.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../accounts/account_host_harness.dart';
import '../accounts/account_switcher_support.dart';
import 'space_list_rig.dart' show ListServer, games, password, quickKey, space;

const firstOrigin = 'https://first.example';
const secondOrigin = 'https://second.example';

final second = space('Second', username: 'me');

final listKey = SpaceListKey(
  salt: Uint8List.fromList(List.filled(16, 9)),
  bytes: Uint8List.fromList(List.filled(32, 7)),
);

class SpaceListApp {
  late final AccountHarness h;
  final servers = {firstOrigin: ListServer(), secondOrigin: ListServer()};
  late final SpaceListKeeper keeper;

  /// What the live socket of each Space delivers.
  final events = {
    for (final origin in [firstOrigin, secondOrigin])
      origin: StreamController<api.ServerEvent>.broadcast(),
  };

  ListServer get first => servers[firstOrigin]!;

  static Future<SpaceListApp> start(
    WidgetTester tester, {
    bool on = true,
    bool answering = true,
    Size size = const Size(1280, 800),
  }) async {
    SharedPreferences.setMockInitialValues({});
    final app = SpaceListApp();
    final records = SpaceRecords({
      for (final listed in [second, games])
        spaceKeyOf(listed.origin): SpaceRecord.listed(listed, 1),
    });
    app.h = await twoServers(
      tester,
      size: size,
      extraOverrides: [
        meProvider.overrideWith((ref) {
          if (!answering) return Completer<api.Me>().future;
          final id = ref.watch(sessionProvider).tokens?.userId ?? '';
          return Future.value(
            api.Me(
              id: id,
              username: 'me',
              displayName: 'Me',
              createdAt: 0,
              permissions: 0,
            ),
          );
        }),
        spaceListKeeperProvider.overrideWith((ref) => app.keeper),
        liveEventsProvider.overrideWith(
          (ref) =>
              app.events[ref.read(serverUrlProvider).origin]?.stream ??
              const Stream.empty(),
        ),
        apiProvider.overrideWith(
          (ref) =>
              (app.servers[ref.read(serverUrlProvider).origin] ?? ListServer())
                  .api,
        ),
      ],
      before: (h) async {
        app.keeper = createSpaceListKeeper(
          h.keys,
          h.host,
          Uri.parse(firstOrigin),
          makeKey: quickKey,
        );
        if (!on) return;
        await SpaceListStore(h.keys).save(
          SavedSpaceList(
            userId: 'ann',
            on: true,
            keys: [listKey],
            records: records,
          ),
        );
        app.first
          ..sealed = await lockSpaceList(records, listKey, userId: 'ann')
          ..proof = Uint8List.fromList(listKey.proof)
          ..revision = 1;
      },
    );
    addTearDown(app.keeper.dispose);
    for (final events in app.events.values) {
      addTearDown(events.close);
    }
    // The harness starts no account services, and this is the one they would.
    for (final r in app.h.host.accounts) {
      r.container.listen(spaceListWatchProvider, (_, _) {});
    }
    await app.settle(tester);
    return app;
  }

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    bool dark = false,
    Key? boundary,
  }) async {
    await tester.pumpWidget(
      HostRoot(host: h.host, dark: dark, boundary: boundary, child: child),
    );
    await settle(tester);
  }

  /// What another device writes when it takes [origin] off every device.
  Future<void> removeElsewhere(WidgetTester tester, String origin) async {
    final records = keeper.saved.records.stamped(
      origin,
      SpaceRecord.gone,
      now: DateTime.now().millisecondsSinceEpoch,
    );
    await run(tester, () => first.plantWith(listKey, records, 'ann'));
    events[firstOrigin]!.add(const api.SpaceListChanged());
    await settle(tester);
  }

  Future<void> openSwitcher(
    WidgetTester tester, {
    bool dark = false,
    Key? boundary,
  }) async {
    await show(
      tester,
      dark: dark,
      boundary: boundary,
      const Padding(
        padding: EdgeInsets.all(16),
        child: AccountSwitcherTrigger(child: Text('Home')),
      ),
    );
    await tester.tap(find.byKey(AccountSwitcherTrigger.triggerKey));
    await settle(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(pumpEventQueueTimes);
    }
    await tester.pump();
  }

  /// Runs [step] to its end, on the test's clock and the real one by turns, as the keeper's work needs both.
  Future<T> run<T>(WidgetTester tester, Future<T> Function() step) async {
    var done = false;
    final work = step().whenComplete(() => done = true);
    for (var i = 0; i < 100 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(pumpEventQueueTimes);
    }
    if (!done) fail('the step never ended');
    return work;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  ProviderContainer containerOf(String origin) =>
      h.host.runtimeFor(origin)!.container;

  List<String> get accounts => [
    for (final r in h.host.accounts) r.account!.origin,
  ];
}

const typedPassword = password;
