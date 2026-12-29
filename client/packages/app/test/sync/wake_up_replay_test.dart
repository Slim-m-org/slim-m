// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app waking after a night asleep, in the real shell at phone width against a server that counts:
/// one refresh, each read once, nothing refused, and a voice page that can be joined.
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
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../features/voice/fake_voice_session.dart';
import '../support/fake_mic_preview.dart';
import '../support/fake_sound_player.dart';
import '../support/wake_up_server.dart';

class _Phone {
  _Phone(this.tester, this.server, this.container, this.db);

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

  Future<void> close() async {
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

Future<_Phone> _launch(WidgetTester tester, WakeUpServer server) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
  final phone = _Phone(tester, server, container, db);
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

const _unknownRoster = "Can't see who is here.";

void _expectNoVoiceError(WidgetTester tester) {
  expect(find.text(_unknownRoster), findsNothing);
  _expectNoHold(tester);
}

void _expectNoHold(WidgetTester tester) {
  for (final hold in JoinHold.values) {
    expect(find.text(hold.message), findsNothing);
  }
}

/// Each asked for before the socket is up and again after it, since the first answer is what the page opens with.
const _readTwice = {'/me', '/notifications/schedule'};

void main() {
  testWidgets('a cold start with a lapsed token, then a voice channel', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 12);
    final phone = await _launch(tester, server);
    await phone.untilLive();
    phone.router.go(Routes.channel('voice-3'));
    await phone.pass(const Duration(seconds: 3));

    _expectNoVoiceError(tester);
    expect(phone.container.read(voiceControllerProvider).channelId, 'voice-3');
    phone.expectCalm('cold, a voice channel at once', atMost: 54);
    await phone.close();
  });

  testWidgets('a cold start that stays on the list', (tester) async {
    final server = WakeUpServer(voiceChannels: 12);
    server.inCall['voice-0'] = ['u-ada'];
    final phone = await _launch(tester, server);
    await phone.untilLive();
    await phone.pass(const Duration(seconds: 1));
    expect(phone.inCall('voice-0'), ['u-ada']);
    await phone.pass(const Duration(seconds: 2));

    phone.expectCalm('cold, on the list', atMost: 42);
    expect(server.readAgain.keys, unorderedEquals(_readTwice));
    await phone.close();
  });

  for (final (name, ends) in [
    ('ended', (WakeUpSocket socket) => socket.ends()),
    ('went mute long ago', (WakeUpSocket socket) => socket.dies()),
  ]) {
    testWidgets('back from the background, the socket $name', (tester) async {
      final server = WakeUpServer(voiceChannels: 12);
      final phone = await _launch(tester, server);
      await phone.pass(const Duration(seconds: 5));
      phone.sleep();
      ends(server.sockets.last);
      await phone.pass(const Duration(seconds: 60));
      server.lapse(phone.container.read(sessionProvider));
      server.inCall['voice-0'] = ['u-ada'];
      server.served.clear();
      phone.wake();
      await phone.pass(const Duration(seconds: 2));
      expect(phone.inCall('voice-0'), ['u-ada']);
      await phone.pass(const Duration(seconds: 7));

      phone.expectCalm('back, the socket $name', atMost: 36);
      expect(server.readAgain, isEmpty);
      await phone.close();
    });
  }

  testWidgets('back to a socket that looks alive but is not', (tester) async {
    final server = WakeUpServer(voiceChannels: 12);
    final phone = await _launch(tester, server);
    await phone.pass(const Duration(seconds: 5));
    phone.sleep();
    await phone.pass(const Duration(seconds: 1));
    server.sockets.last.dies();
    server.lapse(phone.container.read(sessionProvider));
    server.inCall['voice-0'] = ['u-ada'];
    server.served.clear();
    phone.wake();
    expect(phone.container.read(syncControllerProvider), SyncStatus.live);
    // The check of the socket takes longer than who is in a call may wait.
    await phone.pass(const Duration(milliseconds: 2500));
    expect(phone.inCall('voice-0'), ['u-ada']);
    await phone.pass(const Duration(seconds: 8));

    phone.expectCalm('back, a dead socket', atMost: 50);
    await phone.close();
  });

  testWidgets('a voice channel opened while the account has no reads left', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 3);
    final phone = await _launch(tester, server);
    await phone.pass(const Duration(seconds: 10));
    server.spendReads();
    server.served.clear();
    phone.router.go(Routes.channel('voice-1'));
    for (var i = 0; i < 100; i++) {
      await phone.pass(const Duration(milliseconds: 100));
      _expectNoHold(tester);
    }
    _expectNoVoiceError(tester);
    expect(server.withStatus(429), greaterThan(0));
    expect(phone.container.read(voiceControllerProvider).channelId, 'voice-1');
    await phone.close();
  });
}
