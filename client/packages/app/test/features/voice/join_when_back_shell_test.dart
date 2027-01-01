// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join that waits for its server, in the real shell behind the real router: it opens the call
/// only while the person has the waiting page before them.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/routing/call_press.dart';
import 'package:slimm_app/src/features/settings/providers/notification_sound_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_text_pane.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sound_player.dart';
import '../../support/fake_sync.dart';
import '../settings/home_shell_harness.dart' show quietClient, tokens;
import 'voice_controller_harness.dart' show FakeSession, voiceApi;

const _channel = '018f0000-0000-7000-8000-0000000000c1';
const _away = "The server can't be reached. You'll join when it's back.";
const _wasAway = "The server couldn't be reached.";

class _World {
  _World(this.tester, this.container, this.db, this.router);

  final WidgetTester tester;
  final ProviderContainer container;
  final SlimmDatabase db;
  final GoRouter router;
  bool away = true;

  String? get call => container.read(voiceControllerProvider).channelId;

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> comesBack() async {
    away = false;
    container.read(syncResyncProvider.notifier).state++;
    await settle();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 1));
    await db.close();
  }
}

Future<_World> _waiting(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
  bool phone = false,
  Future<void>? elsewhereAnswer,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late final _World world;
  final quiet = quietClient();
  final voice = voiceApi();
  final db = SlimmDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      databaseProvider.overrideWith((ref) => db),
      mobileLifecycleHostProvider.overrideWithValue(phone),
      notificationSoundControllerProvider.overrideWith(
        (ref) => NotificationSoundController(ref, player: SilentSoundPlayer()),
      ),
      voiceRosterProvider(_channel).overrideWith((ref) => const Stream.empty()),
      if (elsewhereAnswer != null)
        voiceElsewhereCheckProvider.overrideWithValue((_) async {
          await elsewhereAnswer;
          return null;
        }),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
      apiProvider.overrideWith((ref) {
        final client = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: MockClient((request) async {
            final path = request.url.path;
            final passedOn = http.Request(request.method, request.url);
            final isVoice =
                path == '/voice/transcription-notice' ||
                path.endsWith('/voice/token') ||
                path.endsWith('/voice/heartbeat');
            if (!isVoice) {
              return http.Response.fromStream(await quiet.send(passedOn));
            }
            if (world.away) throw http.ClientException('Connection refused');
            return http.Response.fromStream(await voice.send(passedOn));
          }),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  container
      .read(chosenServerProvider.notifier)
      .restore(Uri.parse('http://localhost:8080'));
  final store = await container.read(storeProvider.future);
  await store.upsertChannels([
    const api.Channel(
      id: _channel,
      name: 'lounge',
      kind: 'voice',
      createdAt: 0,
    ),
  ]);
  final router = container.read(routerProvider);
  world = _World(tester, container, db, router);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.pump();
  router.go(Routes.channel(_channel), extra: CallPress());
  await world.settle();
  expect(find.text(_away), findsOneWidget);
  return world;
}

void main() {
  testWidgets('with the page before the person, the call opens', (
    tester,
  ) async {
    final world = await _waiting(tester);
    await world.comesBack();
    expect(world.call, _channel);
    await world.close();
  });

  final covers = <String, Future<void> Function(_World)>{
    'settings on top': (world) async =>
        unawaited(world.router.push(Routes.personalSettings)),
    'a dialog on top': (world) async => unawaited(
      showDialog<void>(
        context: world.router.routerDelegate.navigatorKey.currentContext!,
        builder: (_) => const Dialog(child: Text('a question')),
      ),
    ),
    "a dialog in the shell's own navigator": (world) async => unawaited(
      showDialog<void>(
        context: world.tester.element(find.text(_away)),
        useRootNavigator: false,
        builder: (_) => const Dialog(child: Text('a question')),
      ),
    ),
    'a full page without an address on top': (world) async => unawaited(
      world.router.routerDelegate.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Text('a picture')),
      ),
    ),
    'something above every page, as the app lock': (world) async =>
        world.container.read(pageCoversProvider.notifier).state++,
  };
  for (final MapEntry(key: name, value: cover) in covers.entries) {
    for (final (kind, size) in [
      ('wide', const Size(1400, 900)),
      ('narrow', const Size(390, 800)),
    ]) {
      testWidgets('$name leaves the join to the person: $kind', (tester) async {
        final world = await _waiting(tester, size: size);
        await cover(world);
        await world.settle();
        await world.comesBack();
        await tester.pump(const Duration(minutes: 1));
        expect(world.call, isNull);
        expect(find.text(_wasAway, skipOffstage: false), findsOneWidget);
        await world.close();
      });
    }
  }

  testWidgets('a page opened while the join is being made still stops it', (
    tester,
  ) async {
    final answer = Completer<void>();
    final world = await _waiting(tester, elsewhereAnswer: answer.future);
    await world.comesBack();
    expect(find.text(_away), findsNothing);
    unawaited(world.router.push(Routes.personalSettings));
    await world.settle();
    answer.complete();
    await world.settle();
    expect(world.call, isNull);
    expect(find.text(_wasAway, skipOffstage: false), findsOneWidget);
    await world.close();
  });

  testWidgets('the open drawer of a phone leaves the join to the person', (
    tester,
  ) async {
    final world = await _waiting(tester, size: const Size(390, 800));
    await tester.dragFrom(const Offset(2, 400), const Offset(300, 0));
    await world.settle();
    expect(tester.getRect(find.text('Direct messages')).left, greaterThan(0));
    await world.comesBack();
    expect(world.call, isNull);
    await world.close();
  });

  testWidgets('the chat over the call on a phone leaves the join too', (
    tester,
  ) async {
    final world = await _waiting(tester, size: const Size(390, 800));
    world.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await world.settle();
    await world.comesBack();
    expect(world.call, isNull);
    await world.close();
  });

  for (final (phone, joins) in [(true, isNull), (false, _channel)]) {
    testWidgets(
      phone
          ? 'a phone with the app in the background does not join'
          : 'a computer whose window is not in front joins',
      (tester) async {
        final world = await _waiting(tester, phone: phone);
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        if (phone) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        }
        await world.comesBack();
        expect(world.call, joins);
        if (phone) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        }
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await world.close();
      },
    );
  }
}
