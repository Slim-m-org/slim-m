// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone whose app sleeps and wakes against a [WakeUpServer].
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity_reporter.dart';
import 'package:slimm_app/src/features/settings/providers/notification_sound_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../features/voice/fake_voice_session.dart';
import 'fake_mic_preview.dart';
import 'fake_sound_player.dart';
import 'wake_up_server.dart';

/// The running app and the server it talks to.
class WakeUpPhone {
  WakeUpPhone(this.tester, this.server, this.container, this.db);

  final WidgetTester tester;
  final WakeUpServer server;
  final ProviderContainer container;
  final SlimmDatabase db;

  GoRouter get router => container.read(routerProvider);

  /// The real turn is for a cancelled subscription, whose future ends outside the test's clock.
  Future<void> pass(Duration time) async {
    const step = Duration(milliseconds: 20);
    for (var at = Duration.zero; at < time; at += step) {
      await tester.pump(step);
      await tester.runAsync(() async {});
    }
  }

  Future<void> untilLive() async {
    for (var i = 0; i < 500; i++) {
      if (container.read(syncControllerProvider) == SyncStatus.live) return;
      await pass(const Duration(milliseconds: 20));
    }
    fail('the app never went live');
  }

  void sleep() {
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void wake() {
    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  bool _closed = false;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await pass(const Duration(seconds: 3));
    await db.close();
  }

  List<String>? inCall(String channelId) => container
      .read(currentVoiceRosterProvider(channelId))
      .valueOrNull
      ?.map((p) => p.userId)
      .toList();

  /// Printed, so the numbers of a waking can be read off a run.
  void expectCalm(String what, {required int atMost}) {
    final lines = server.byRoute.entries.map((e) => '${e.value} ${e.key}');
    debugPrint(
      '$what: ${server.served.length} requests, '
      '401: ${server.withStatus(401)}, 429: ${server.withStatus(429)}\n'
      '  ${lines.join('\n  ')}',
    );
    expect(server.withStatus(401), 0);
    expect(server.withStatus(429), 0);
    expect(server.timesAsked('/auth/refresh'), 1);
    expect(server.served.length, lessThanOrEqualTo(atMost));
  }
}

/// Starts the app, signed in with a lapsed token, in the real shell at phone width.
Future<WakeUpPhone> launchWakeUpPhone(
  WidgetTester tester,
  WakeUpServer server,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // A phone in use has said so; without it the app takes itself for hidden.
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  SharedPreferences.setMockInitialValues(const {});
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(tokens: WakeUpServer.lapsedPair),
      ),
      databaseProvider.overrideWith((ref) => db),
      mobileLifecycleHostProvider.overrideWithValue(true),
      notificationSoundControllerProvider.overrideWith(
        (ref) => NotificationSoundController(ref, player: SilentSoundPlayer()),
      ),
      quietMicPreview,
      systemIdleProvider.overrideWithValue(null),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
      apiProvider.overrideWith((ref) {
        final client = server.client(ref.watch(sessionProvider));
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  container
      .read(chosenServerProvider.notifier)
      .restore(Uri.parse('http://localhost:8080'));
  final store = await container.read(storeProvider.future);
  await store.upsertChannels(server.channels);
  final phone = WakeUpPhone(tester, server, container, db);
  // A test closes the phone itself; this is for one that failed before it got there.
  addTearDown(phone.close);
  startAccountServices(container);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: phone.router,
      ),
    ),
  );
  return phone;
}
