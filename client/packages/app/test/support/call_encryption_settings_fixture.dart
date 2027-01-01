// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server with encrypted calls to set, for tests and pictures of the settings about them.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../ui_snapshot_support.dart' show snapshotBoundary;
import 'async_wait.dart';
import 'fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// Answers as the server does: 501 with its switch off, and what the channel and the Space say otherwise.
class EncryptionSettingsServer {
  EncryptionSettingsServer({
    this.available = 'all',
    this.isAllowed = true,
    this.isChannelOn = false,
    this.isRunning = false,
    this.transcription = 'off',
    this.refusesPatch = false,
  });

  String available;
  bool isAllowed;
  bool isChannelOn;
  bool isRunning;
  String transcription;
  bool refusesPatch;
  final sent = <Map<String, dynamic>>[];

  Map<String, Object?> get _channel => {
    'id': 'c1',
    'name': 'lounge',
    'kind': 'voice',
    'created_at': 0,
    'call_encrypted': isChannelOn,
  };

  String? get _normalBecause => available != 'all' || !isChannelOn
      ? 'channel'
      : isAllowed
      ? null
      : 'space';

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Response answer(http.Request request) {
    final path = request.url.path;
    if (request.method != 'GET' && request.body.isNotEmpty) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      sent.add(body);
      if (refusesPatch) return _json({'error': 'boom'}, 500);
      isAllowed = body['allowed'] as bool? ?? isAllowed;
      isChannelOn = body['call_encrypted'] as bool? ?? isChannelOn;
    }
    final isOff = available == 'off';
    return switch (path) {
      '/channels/c1/voice/encryption' when isOff => _json({
        'error': 'encrypted calls are not switched on',
      }, 501),
      '/channels/c1/voice/encryption' => _json({
        'encrypted': _normalBecause == null,
        'normal_because': _normalBecause,
        'running': isRunning,
      }),
      '/space/encrypted-calls' => _json({
        'allowed': isAllowed,
        'available': available,
      }),
      '/space/settings' => _json({
        'join_policy': 'invite',
        'call_transcription': transcription,
      }),
      '/space/screen-share' => _json({'max_height': 1080}),
      '/channels' when request.method == 'GET' => _json([_channel]),
      '/channels' || '/channels/c1' => _json(_channel),
      _ => _json({'enabled': false}),
    };
  }
}

Future<void> pumpEncryptionSettings(
  WidgetTester tester,
  EncryptionSettingsServer server,
  Widget child, {
  int permissions = Perm.manageServer | Perm.manageChannels,
  Size size = const Size(800, 700),
  bool dark = false,
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        myPermissionsProvider.overrideWithValue(permissions),
        mockApiOverride((request) async => server.answer(request)),
      ],
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark
              ? buildTheme(Brightness.dark, AppTokens.dark)
              : buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.s16),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 30);
}
