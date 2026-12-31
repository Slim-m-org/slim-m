// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A stand-in for a Space that asks new people something, from both sides:
/// the account that waits, and whoever lets it in.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/features/join_wait/providers/join_wait_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../features/first_run/first_run_harness.dart' show FakePush;
import 'async_wait.dart';
import 'fake_api.dart';
import 'link_modal_rig.dart' show linkedAccountJson;

const joinTokens = api.TokenPair(
  userId: 'u-new',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 1 << 50,
);

final _address = Uri.parse('https://chat.example');

const rightMailCode = '123456';

http.Response joinJson(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

final class JoinServer {
  JoinServer({this.steps = const [], this.permissions = 0});

  /// The steps still open, in the server's order.
  List<String> steps;
  int permissions;
  bool isTrial = false;
  List<String> providers = ['discord'];
  bool isLinked = false;
  bool isNotFound = false;
  bool canMail = true;
  bool isCodeSent = false;
  bool isGone = false;
  bool isDown = false;
  bool hasChecks = true;

  /// Whether the list of who waits answers with a failure.
  bool failsWaiting = false;

  final waiting = <Map<String, Object?>>[];
  Map<String, Object?> checks = {
    'approval': false,
    'invite_counts': false,
    'returning': 'off',
    'returning_active': false,
    'known_account': false,
    'known_account_available': true,
    'email': false,
    'email_available': true,
    'email_failing': false,
  };
  Map<String, Object?> gate = {
    'enabled': true,
    'rules': 'Be kind, and assume good intent.\nNo spam or ads.',
    'rules_channel_id': null,
    'joins_paused': false,
  };

  String joinPolicy = 'open';

  bool hasTrials = false;

  /// Whether the server knows the limits of the first day.
  bool hasLimit = true;

  /// `join_checks` of `/version`, which the sign-up form reads.
  Map<String, Object?>? ahead;

  /// Every request as `METHOD /path`, and the bodies that came with one.
  final asked = <String>[];
  final sent = <(String, Map<String, dynamic>)>[];

  int count(String request) => asked.where((r) => r == request).length;

  Map<String, Object?> get _status => {
    'waiting': steps.isNotEmpty,
    'steps': steps,
    if (steps.isNotEmpty) 'since': 1,
    if (steps.contains('link'))
      'link': {'providers': providers, 'not_found': isNotFound},
    if (steps.contains('email'))
      'email': {'available': canMail, 'code_sent': isCodeSent},
  };

  void addWaiting(
    String name, {
    List<String> reasons = const ['approval'],
    String? invitedBy,
    bool isTrial = false,
    String? role,
    bool canAccept = true,
    Duration ago = const Duration(minutes: 5),
  }) => waiting.add({
    'user_id': 'u-$name',
    'username': name.toLowerCase().replaceAll(' ', '_'),
    'display_name': name,
    'since': DateTime.now().subtract(ago).millisecondsSinceEpoch,
    'expires_at': null,
    'reasons': reasons,
    'is_trial': isTrial,
    'invited_by': invitedBy,
    'powerful_role': role,
    'can_accept': canAccept,
  });

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    final what = '${request.method} $path';
    asked.add(what);
    if (isDown) throw http.ClientException('no network');
    if (isGone) {
      return joinJson({
        'error': 'the account is gone',
        'code': 'account_deleted',
      }, 401);
    }
    final body = request.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    if (request.method != 'GET') sent.add((what, body));
    if (path.startsWith('/join/requests/')) return _decide(path);
    return switch (what) {
      'GET /join/status' when hasChecks => joinJson(_status),
      'POST /join/email' => _sendCode(),
      'POST /join/email/confirm' => _confirm(body['code'] as String),
      'GET /me' => joinJson({
        'id': joinTokens.userId,
        'username': 'river',
        'display_name': 'River',
        'created_at': 1,
        'permissions': permissions,
        'trial': isTrial,
      }),
      'GET /space/rules' => joinJson({
        'rules': gate['rules'],
        'rules_channel_id': null,
        'pending': steps.contains('rules'),
      }),
      'POST /space/rules/accept' => _done('rules'),
      'GET /me/links' => joinJson([if (isLinked) linkedAccountJson('discord')]),
      'GET /join/requests' when failsWaiting => joinJson({'error': 'no'}, 500),
      'GET /join/requests' when hasChecks => _waitingPage(
        request.url.queryParameters,
      ),
      'GET /space/join-checks' when hasChecks => joinJson(checks),
      'PATCH /space/join-checks' => () {
        checks = {...checks, ...body};
        return joinJson(checks);
      }(),
      'GET /space/join-gate' => joinJson(gate),
      'PUT /space/join-gate' => () {
        gate = body;
        return joinJson(gate);
      }(),
      'PATCH /space/settings' => () {
        joinPolicy = body['join_policy'] as String? ?? joinPolicy;
        if (checks['returning'] == 'auto') {
          checks = {...checks, 'returning_active': joinPolicy == 'open'};
        }
        return joinJson({'join_policy': joinPolicy});
      }(),
      'GET /space/settings' => joinJson({
        'join_policy': joinPolicy,
        if (hasLimit) 'new_account_limit_seconds': 86400,
        if (hasLimit) 'new_account_limit_automatic': true,
        'trial_accounts': hasTrials,
        'totp_policy': 'optional',
      }),
      'GET /version' => joinJson({
        'name': 'slim-m',
        'space_name': 'Hearth',
        'version': '0.172.0',
        'protocol': 1,
        'capabilities': ['report', 'block'],
        'join_checks': ?ahead,
      }),
      'GET /channels' => joinJson(const <Object>[]),
      _ => joinJson({'error': 'not found'}, 404),
    };
  }

  http.Response _waitingPage(Map<String, String> query) {
    final after = waiting.indexWhere((p) => p['user_id'] == query['after']);
    final rest = waiting.skip(after + 1);
    final page = rest.take(int.parse(query['limit'] ?? '50')).toList();
    return joinJson({
      'requests': page,
      'total': waiting.length,
      'next': page.length < rest.length ? page.last['user_id'] : null,
    });
  }

  http.Response _done(String step) {
    steps = [...steps]..remove(step);
    return http.Response('', 204);
  }

  http.Response _sendCode() {
    isCodeSent = true;
    return joinJson({'expires_at': 1 << 50, 'resend_after_seconds': 60}, 202);
  }

  http.Response _confirm(String code) {
    if (code != rightMailCode) {
      return joinJson({
        'error': 'that code is not right, or it has run out',
        'code': 'email_code_wrong',
      }, 400);
    }
    _done('email');
    return joinJson(_status);
  }

  http.Response _decide(String path) {
    waiting.removeWhere((person) => path.contains('${person['user_id']}/'));
    return http.Response('', 204);
  }
}

typedef JoinRig = ({ProviderContainer container, FakePush push});

/// Mounts [child] signed in on [server], in the look of a picture.
Future<JoinRig> pumpJoin(
  WidgetTester tester,
  JoinServer server,
  Widget child, {
  Size size = const Size(1280, 800),
  Brightness brightness = Brightness.light,
  double textScale = 1,
  Stream<api.ServerEvent> events = const Stream.empty(),
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues(const {});
  final push = FakePush(PushStatus.unsupportedPlatform);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      mockApiOverride(server.answer),
      serverUrlProvider.overrideWith((ref) => _address),
      firstContactServersProvider.overrideWith(
        (ref) => {identityHandleFor(_address)},
      ),
      probeApiProvider.overrideWithValue(
        (baseUrl) => api.SlimmApi(
          baseUrl: baseUrl,
          httpClient: MockClient(server.answer),
        ),
      ),
      liveEventsProvider.overrideWithValue(events),
      pushControllerProvider.overrideWith((ref) => push),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  await container.read(preferencesProvider.future);
  container.read(sessionProvider).set(joinTokens);
  if (server.steps.isNotEmpty) {
    container.read(joinWaitProvider.notifier).refused();
  }
  final isDark = brightness == Brightness.dark;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: const Key('ui_snapshot_boundary'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(
            brightness,
            isDark ? AppTokens.dark : AppTokens.light,
          ),
          home: child,
        ),
      ),
    ),
  );
  await settleJoin(tester);
  return (container: container, push: push);
}

/// Lets answers in flight and the frames after them land.
Future<void> settleJoin(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await pumpFrames(tester, frames: 4);
    await tester.pump(const Duration(milliseconds: 120));
  }
}
