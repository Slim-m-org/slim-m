// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one-time notice before a member's first join while the Space transcribes
/// every call (decision 0113): it asks once, Cancel does not join, Join records
/// the acknowledgement and then joins, and an acknowledged member sees nothing.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/transcription_notice.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

const _title = 'Calls in this Space are transcribed';

Widget _harness(ProviderContainer container) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    theme: buildTheme(Brightness.light, AppTokens.light),
    home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
  ),
);

class _Notice {
  _Notice({
    required this.mode,
    required this.acknowledged,
    this.voiceCommands = false,
  });

  final String mode;
  bool acknowledged;
  final bool voiceCommands;
  final calls = <String>[];

  /// While true the notice read answers 500.
  bool failing = false;

  http.Client client() {
    final base = voiceApi();
    return MockClient((request) async {
      final path = request.url.path;
      if (path == '/voice/transcription-notice') {
        calls.add('GET');
        if (failing) return http.Response('', 500);
        return http.Response(
          jsonEncode({
            'mode': mode,
            'acknowledged': acknowledged,
            'voice_commands': voiceCommands,
            'phrase': 'hey orbit',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/voice/transcription-notice/ack') {
        calls.add('ACK');
        acknowledged = true;
        return http.Response('', 204);
      }
      return base.send(request).then(http.Response.fromStream);
    });
  }
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    harness.container.dispose();
  }

  Future<VoiceController> open(
    WidgetTester tester,
    _Notice notice, {
    Size size = const Size(1000, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = harness.controllerWith(FakeSession(), notice.client());
    await tester.pumpWidget(_harness(harness.container));
    await settle(tester);
    return controller;
  }

  for (final (name, size) in [
    ('desktop', const Size(1000, 900)),
    ('phone', const Size(390, 800)),
  ]) {
    group(name, () {
      testWidgets('the first join asks, and Join acknowledges then joins', (
        tester,
      ) async {
        final notice = _Notice(mode: 'always', acknowledged: false);
        final controller = await open(tester, notice, size: size);

        expect(find.text(_title), findsOneWidget);
        expect(controller.state.channelId, isNull);
        expect(notice.calls, ['GET']);

        await tester.tap(find.byKey(transcriptionNoticeJoinKey));
        await settle(tester);
        await settle(tester);

        expect(notice.calls, ['GET', 'ACK']);
        expect(controller.state.channelId, 'channel-1');
        await unmount(tester);
      });

      testWidgets('with voice commands on it says how to mark a moment', (
        tester,
      ) async {
        final notice = _Notice(
          mode: 'always',
          acknowledged: false,
          voiceCommands: true,
        );
        await open(tester, notice, size: size);
        expect(
          find.textContaining(
            'Say "hey orbit, mark that" to mark a moment, or "pause stream" or "play stream" to control a stream. "kick" and "timeout" with a name ask the speaker to confirm in the app.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(transcriptionNoticeCancelKey));
        await settle(tester);
        await unmount(tester);
      });

      testWidgets('Cancel does not join and acknowledges nothing', (
        tester,
      ) async {
        final notice = _Notice(mode: 'always', acknowledged: false);
        final controller = await open(tester, notice, size: size);

        await tester.tap(find.byKey(transcriptionNoticeCancelKey));
        await settle(tester);

        expect(find.text(_title), findsNothing);
        expect(notice.calls, ['GET']);
        expect(controller.state.channelId, isNull);
        await unmount(tester);
      });
    });
  }

  testWidgets('an acknowledged member joins with no notice', (tester) async {
    final notice = _Notice(mode: 'always', acknowledged: true);
    final controller = await open(tester, notice);
    await settle(tester);

    expect(find.text(_title), findsNothing);
    expect(notice.calls, ['GET']);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  testWidgets('on request mode never shows the notice', (tester) async {
    final notice = _Notice(mode: 'on_request', acknowledged: false);
    final controller = await open(tester, notice);
    await settle(tester);

    expect(find.text(_title), findsNothing);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  testWidgets('a notice that cannot be read blocks the join and offers retry', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: false)..failing = true;
    final controller = await open(tester, notice);
    await settle(tester);

    expect(controller.state.channelId, isNull);
    expect(
      find.text('Could not check the transcription notice.'),
      findsOneWidget,
    );
    expect(find.text(_title), findsNothing);

    notice.failing = false;
    await tester.tap(find.text('Try again'));
    await settle(tester);

    expect(find.text(_title), findsOneWidget);
    expect(controller.state.channelId, isNull);
    await tester.tap(find.byKey(transcriptionNoticeJoinKey));
    await settle(tester);
    await settle(tester);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  testWidgets('switching from another call shows the notice before joining', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: false);
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = FakeSession();
    final controller = harness.controllerWith(session, notice.client());
    await controller.join('channel-2');
    session.emitState(VoiceSessionState.connected);
    await tester.pumpWidget(_harness(harness.container));
    await settle(tester);

    expect(find.text('Switch to this call'), findsOneWidget);
    await tester.tap(find.text('Switch to this call'));
    await settle(tester);

    expect(find.text(_title), findsOneWidget);
    expect(controller.state.channelId, 'channel-2');
    await tester.tap(find.byKey(transcriptionNoticeJoinKey));
    await settle(tester);
    session.emitState(VoiceSessionState.connected);
    await settle(tester);
    expect(controller.state.channelId, 'channel-1');
    expect(notice.calls, ['GET', 'ACK']);
    await unmount(tester);
  });
}
