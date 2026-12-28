// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first-run gate over a stand-in shell, wired the way the app wires it:
/// a due account, a seeded local store, a recording api and a real router.
/// A new member is not shown setup by themselves, so it is opened for them.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/features/first_run/widgets/avatar_patterns.dart';
import 'package:slimm_app/src/features/first_run/widgets/first_run_avatar_patterns.dart';
import 'package:slimm_app/src/features/first_run/widgets/first_run_gate.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart' hide Message;
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_mic_preview.dart';
import '../voice/voice_snapshot_fixtures.dart' show SnapshotVoiceController;

final harnessNow = DateTime.utc(2026, 10, 18, 12);

class _Server extends ChosenServer {
  @override
  Uri? build() => Uri.parse('https://space.test');
}

class FakePush extends StateNotifier<PushStatus> implements PushController {
  FakePush(super.status, {this.answer});
  var registers = 0;

  /// What the OS prompt leaves the device at; null leaves it as it was.
  final PushStatus? answer;

  @override
  Future<void> register() async {
    registers++;
    if (answer != null) state = answer!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Channel harnessChannel(
  String id,
  String kind,
  int cursor, {
  int createdAt = 0,
}) => Channel(
  id: id,
  name: id,
  kind: kind,
  createdAt: createdAt,
  position: 0,
  cursor: cursor,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

class FirstRunRig {
  FirstRunRig(this.container, this.requests, this.push, this.db);
  final ProviderContainer container;
  final List<http.Request> requests;
  final FakePush push;
  final SlimmDatabase db;

  Iterable<http.Request> sent(String method, String path) =>
      requests.where((r) => r.method == method && r.url.path == path);
}

Future<FirstRunRig> pumpFirstRun(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
  Brightness brightness = Brightness.light,
  Duration accountAge = const Duration(minutes: 5),
  Map<String, Object> prefs = const {},
  PushStatus pushStatus = PushStatus.unsupportedPlatform,
  PushStatus? pushAnswer,
  http.Response? Function(http.Request request)? respond,
  List<Channel>? channels,
  String? inviter,
  bool description = true,
  bool icon = false,
  Uint8List? banner,
  bool voice = true,
  bool openSetup = true,
  bool Function()? isTrial,
  double textScale = 1,
  Widget shell = const Scaffold(body: Text('shell')),
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues(prefs);
  final db = SlimmDatabase(NativeDatabase.memory());
  final store = MessageStore(db);
  for (final c in channels ?? defaultChannels) {
    await db.into(db.channels).insert(c);
  }
  // The encode needs the real event loop, and runAsync cannot nest in a wait.
  final png = (await tester.runAsync(
    () => renderPatternPng(
      AvatarPattern.rings,
      accountId: 'u1',
      base: const Color(0xFF1A6E94),
    ),
  ))!;
  final requests = <http.Request>[];
  final push = FakePush(pushStatus, answer: pushAnswer);
  final container = ProviderContainer(
    overrides: [
      avatarPatternRendererProvider.overrideWithValue(
        (pattern, {required accountId, required base}) async => png,
      ),
      fakeMicPreview(FakeMicSource()),
      ...overrides,
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'u1',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      apiProvider.overrideWith(
        (ref) => api.SlimmApi(
          baseUrl: Uri.parse('https://space.test'),
          session: ref.watch(sessionProvider),
          httpClient: MockClient((request) async {
            requests.add(request);
            final custom = respond?.call(request);
            if (custom != null) return custom;
            return _handle(
              request,
              description: description,
              icon: icon,
              banner: banner,
              voice: voice,
            );
          }),
        ),
      ),
      meProvider.overrideWith(
        (ref) => api.Me(
          id: 'u1',
          username: 'ada',
          displayName: 'Ada',
          createdAt: harnessNow.subtract(accountAge).millisecondsSinceEpoch,
          permissions: 0,
          trial: isTrial?.call() ?? false,
        ),
      ),
      storeProvider.overrideWith((ref) => store),
      databaseProvider.overrideWith((ref) => db),
      chosenServerProvider.overrideWith(_Server.new),
      firstRunClockProvider.overrideWithValue(() => harnessNow),
      pushControllerProvider.overrideWith((ref) => push),
      voiceControllerProvider.overrideWith(
        (ref) => SnapshotVoiceController(ref, const VoiceState()),
      ),
      if (inviter != null)
        firstRunInviterProvider.overrideWith((ref) => inviter),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => FirstRunGate(child: shell),
      ),
      GoRoute(
        path: Routes.channelPattern,
        builder: (_, state) => FirstRunGate(
          child: Scaffold(
            body: Text('channel:${state.pathParameters['channelId']}'),
          ),
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: const Key('ui_snapshot_boundary'),
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: brightness == Brightness.dark
              ? buildTheme(Brightness.dark, AppTokens.dark)
              : buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
        ),
      ),
    ),
  );
  await settle(tester);
  final setup = container.read(firstRunControllerProvider);
  if (openSetup && setup.landing) {
    container.read(firstRunControllerProvider.notifier).start();
    await settle(tester);
  }
  return FirstRunRig(container, requests, push, db);
}

/// Real async work (the store, the api mock) runs outside the fake clock.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final defaultChannels = [
  harnessChannel('busy', 'text', 40, createdAt: 2),
  harnessChannel('general', 'text', 3, createdAt: 1),
  harnessChannel('lobby', 'voice', 0),
];

http.Response _handle(
  http.Request request, {
  required bool description,
  required bool icon,
  required bool voice,
  Uint8List? banner,
}) {
  final path = request.url.path;
  if (path == '/space/icon') {
    return http.Response.bytes(
      tinyPng,
      200,
      headers: {'content-type': 'image/png'},
    );
  }
  if (path == '/space/banner') {
    return banner == null
        ? http.Response('{"error":"not_found"}', 404)
        : http.Response.bytes(
            banner,
            200,
            headers: {'content-type': 'image/png'},
          );
  }
  if (path == '/space/settings') {
    return http.Response('{"error":"forbidden"}', 403);
  }
  if (path == '/version') {
    return _json({
      'name': 'slim-m',
      'version': '0.0.0',
      'protocol': 1,
      'space_name': 'Lamplight',
      'voice_enabled': voice,
      if (icon) 'icon_updated_at': 1,
      if (description)
        'space_description': 'A small place for the game night crowd.',
    });
  }
  if (path == '/push/preference') {
    return _json({'preference': 'everything'});
  }
  if (path == '/me') {
    return _json({
      'id': 'u1',
      'username': 'ada',
      'display_name': 'Ada',
      'created_at': 0,
      'permissions': 0,
    });
  }
  if (path.endsWith('/avatar')) return http.Response('', 404);
  return _json(<String, Object>{});
}

/// A 1x1 PNG, enough for the banner to decode.
final tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);
