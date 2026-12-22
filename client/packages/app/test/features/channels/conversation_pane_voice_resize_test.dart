// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Resizing the window across the compact line after a hang-up must not join the call again.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/screens/conversation_pane.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/dead_voice_session.dart';
import '../settings/home_shell_harness.dart';

class _CountingSession extends DeadVoiceSession {
  int joinCount = 0;
  final _states = StreamController<VoiceSessionState>.broadcast();
  VoiceSessionState _state = VoiceSessionState.idle;

  @override
  VoiceSessionState get state => _state;

  @override
  Stream<VoiceSessionState> get states => _states.stream;

  @override
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
  }) async {
    joinCount++;
    _state = VoiceSessionState.connected;
    _states.add(_state);
  }

  @override
  Future<void> leave() async {
    _state = VoiceSessionState.idle;
    _states.add(_state);
  }

  @override
  Future<void> dispose() => _states.close();
}

MockClient _server() {
  final quiet = quietClient();
  return MockClient((request) async {
    if (request.url.path.endsWith('/voice/token')) {
      return http.Response(
        jsonEncode({
          'url': 'wss://sfu.invalid',
          'room': 'v1',
          'token': 'jwt',
          'expires_at': 0,
          'can_publish': true,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.url.path.contains('transcription-notice')) {
      return http.Response(
        jsonEncode({'due': false}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return quiet.send(request).then(http.Response.fromStream);
  });
}

void main() {
  testWidgets(
    'resizing across the compact line does not rejoin after a hang-up',
    (tester) async {
      final session = _CountingSession();
      final s = setup(
        httpClient: _server(),
        signedIn: true,
        extraOverrides: [
          initialSyncCompleteProvider.overrideWith((ref) => true),
          voiceRosterProvider.overrideWith(
            (ref, channelId) =>
                const Stream<List<api.VoiceRosterParticipant>>.empty(),
          ),
          voiceElsewhereCheckProvider.overrideWithValue((_) async => null),
          channelJoinMutedProvider.overrideWithValue((_) async => false),
          voiceControllerProvider.overrideWith(
            (ref) => VoiceController(ref, session: session),
          ),
        ],
      );
      final store = await tester.runAsync(
        () => s.container.read(storeProvider.future),
      );
      await store!.upsertChannels([
        const api.Channel(
          id: 'v1',
          name: 'lounge',
          kind: 'voice',
          createdAt: 0,
        ),
      ]);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      Future<void> show(double width) async {
        tester.view.physicalSize = Size(width, 900);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: s.container,
            child: MaterialApp(
              theme: buildTheme(Brightness.light, AppTokens.light),
              home: const Scaffold(body: ConversationPane(channelId: 'v1')),
            ),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
      }

      await show(1400);
      final controller = s.container.read(voiceControllerProvider.notifier);
      final guardRunOut = VoiceState.rejoinGuardWindow * 2;
      expect(session.joinCount, 1, reason: 'the arrival joined once');
      await tester.runAsync(controller.leave);
      await tester.pump();
      // ignore: invalid_use_of_protected_member
      controller.state = controller.state.copyWith(
        justLeftAt: DateTime.now().subtract(guardRunOut),
      );

      await show(500);
      await show(1400);

      expect(session.joinCount, 1, reason: 'a resize is not an arrival');
      await teardown(tester, s.container, s.db);
    },
  );
}
