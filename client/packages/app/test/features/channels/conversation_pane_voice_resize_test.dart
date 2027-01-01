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
import 'package:slimm_data/data.dart' show SlimmDatabase;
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
      final rig = await _rig(tester);
      Future<void> show(double width) async {
        tester.view.physicalSize = Size(width, 900);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: rig.container,
            child: MaterialApp(
              theme: buildTheme(Brightness.light, AppTokens.light),
              home: const Scaffold(body: ConversationPane(channelId: 'v1')),
            ),
          ),
        );
        await _settleJoin(tester);
      }

      await show(1400);
      await _hangUpLongAgo(tester, rig);

      await show(500);
      await show(1400);

      expect(rig.session.joinCount, 1, reason: 'a resize is not an arrival');
      await teardown(tester, rig.container, rig.db);
    },
  );

  // The audit resized the window after hanging up and was back in the call, muted.
  testWidgets('the real shell keeps a hang-up through the same resizes', (
    tester,
  ) async {
    final rig = await _rig(tester);
    final router = testRouter('/channels/v1');
    addTearDown(router.dispose);
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: rig.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
        ),
      ),
    );
    await _settleJoin(tester);
    await _hangUpLongAgo(tester, rig);

    for (final width in [360.0, 800.0, 1280.0]) {
      tester.view.physicalSize = Size(width, 800);
      await _settleJoin(tester);
    }

    expect(rig.session.joinCount, 1, reason: 'a resize is not an arrival');
    await teardown(tester, rig.container, rig.db);
  });
}

typedef _Rig = ({
  ProviderContainer container,
  SlimmDatabase db,
  _CountingSession session,
});

Future<_Rig> _rig(WidgetTester tester) async {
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
    const api.Channel(id: 'v1', name: 'lounge', kind: 'voice', createdAt: 0),
  ]);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  return (container: s.container, db: s.db, session: session);
}

Future<void> _settleJoin(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Leaves the call and dates the hang-up past the short guard, so only the screen's own memory is left.
Future<void> _hangUpLongAgo(WidgetTester tester, _Rig rig) async {
  expect(rig.session.joinCount, 1, reason: 'the arrival joined once');
  final controller = rig.container.read(voiceControllerProvider.notifier);
  await tester.runAsync(controller.leave);
  await tester.pump();
  // ignore: invalid_use_of_protected_member
  controller.state = controller.state.copyWith(
    justLeftAt: DateTime.now().subtract(VoiceState.rejoinGuardWindow * 2),
  );
}
