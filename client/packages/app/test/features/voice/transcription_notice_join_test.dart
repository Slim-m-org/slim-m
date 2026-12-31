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
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/transcription_notice.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/transcription_notice.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_sync.dart';
import 'voice_controller_harness.dart';

const _title = 'Calls in this Space are transcribed';

Widget _harness(ProviderContainer container, {bool isDm = false}) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: VoiceScreen(channelId: 'channel-1', isDm: isDm),
        ),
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

  /// What the notice read fails with, while it does.
  int? failing;

  /// While true only every second read is answered, so each join meets an absent server again.
  bool flapping = false;

  /// While true nobody answers at the server's address.
  bool away = false;

  http.Client client() {
    final base = voiceApi();
    return MockClient((request) async {
      final path = request.url.path;
      if (path == '/voice/transcription-notice') {
        calls.add('GET');
        if (flapping && calls.length.isOdd) return http.Response('', 502);
        if (away) throw http.ClientException('Connection refused');
        if (failing case final status?) return http.Response('', status);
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
    final notice = _Notice(mode: 'always', acknowledged: false)..failing = 500;
    final controller = await open(tester, notice);
    await tester.pump(noticePatience);
    await settle(tester);

    expect(controller.state.channelId, isNull);
    expect(find.text(JoinHold.noticeUnread.message), findsOneWidget);
    expect(find.text(_title), findsNothing);

    notice.failing = null;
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

  testWidgets('a notice refused for a moment holds the join, not the member', (
    tester,
  ) async {
    final notice = _Notice(mode: 'on_request', acknowledged: false)
      ..failing = 429;
    final controller = await open(tester, notice);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Connecting'), findsOneWidget);
    expect(controller.state.channelId, isNull);

    notice.failing = null;
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text(JoinHold.noticeUnread.message), findsNothing);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  testWidgets('Cancel while the notice is asked for again joins nothing', (
    tester,
  ) async {
    final notice = _Notice(mode: 'on_request', acknowledged: false)
      ..failing = 429;
    final controller = await open(tester, notice);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Cancel'));
    notice.failing = null;
    await tester.pump(noticePatience);
    await settle(tester);
    expect(controller.state.channelId, isNull);
    expect(find.text(JoinHold.noticeUnread.message), findsNothing);
    await unmount(tester);
  });

  const away = "The server can't be reached. You'll join when it's back.";

  testWidgets('a join while the server is away is made once it answers', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: true)..away = true;
    final controller = await open(tester, notice);
    await settle(tester);
    expect(find.text(away), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    // A proxy in front of it answers first.
    notice
      ..away = false
      ..failing = 502;
    await tester.pump(const Duration(seconds: 17));
    expect(find.text(away), findsOneWidget);
    expect(controller.state.channelId, isNull);

    notice.failing = null;
    await tester.pump(const Duration(seconds: 17));
    await settle(tester);
    expect(find.text(away), findsNothing);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  testWidgets('a direct message call waits for an absent server too', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: false)..away = true;
    final controller = harness.controllerWith(
      FakeSession(),
      notice.client(),
      extraOverrides: [
        syncControllerProvider.overrideWith(
          (ref) => StubSyncController(ref, SyncStatus.offline),
        ),
      ],
    );
    harness.container.read(syncControllerProvider);
    await tester.pumpWidget(_harness(harness.container, isDm: true));
    await settle(tester);
    expect(find.text(away), findsOneWidget);
    expect(controller.state.channelId, isNull);

    notice.away = false;
    await tester.pump(const Duration(seconds: 17));
    await settle(tester);
    expect(find.text(away), findsNothing);
    expect(controller.state.channelId, 'channel-1');
    expect(find.text(_title), findsNothing, reason: 'no notice in a message');
    await unmount(tester);
  });

  testWidgets('sync back live makes the waiting join at once', (tester) async {
    final notice = _Notice(mode: 'always', acknowledged: false)..failing = 503;
    await open(tester, notice);
    await settle(tester);
    expect(find.text(away), findsOneWidget);

    notice.failing = null;
    harness.container.read(syncResyncProvider.notifier).state++;
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    await tester.tap(find.byKey(transcriptionNoticeCancelKey));
    await settle(tester);
    await unmount(tester);
  });

  testWidgets('a server away for long leaves the join to the person', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: true)..away = true;
    final controller = await open(tester, notice);
    await settle(tester);
    await tester.pump(JoinWhenBack.patience);
    await settle(tester);
    expect(find.text("The server couldn't be reached."), findsOneWidget);

    notice.away = false;
    harness.container.read(syncResyncProvider.notifier).state++;
    await tester.pump(const Duration(minutes: 1));
    expect(controller.state.channelId, isNull);

    await tester.tap(find.text('Try again'));
    await settle(tester);
    await settle(tester);
    expect(controller.state.channelId, 'channel-1');
    await unmount(tester);
  });

  for (final (name, size) in [
    ('desktop', const Size(1000, 900)),
    ('phone', const Size(390, 800)),
  ]) {
    testWidgets('Cancel ends the wait and leaves the ways to join: $name', (
      tester,
    ) async {
      final notice = _Notice(mode: 'always', acknowledged: true)..away = true;
      final controller = await open(tester, notice, size: size);
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.text(away), findsNothing);
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('Join muted'), findsOneWidget);

      notice.away = false;
      harness.container.read(syncResyncProvider.notifier).state++;
      await tester.pump(const Duration(minutes: 1));
      expect(controller.state.channelId, isNull);
      await unmount(tester);
    });
  }

  testWidgets('a server that comes and goes does not prolong the wait', (
    tester,
  ) async {
    final notice = _Notice(mode: 'always', acknowledged: true)..flapping = true;
    final controller = await open(tester, notice);
    await settle(tester);
    expect(find.text(away), findsOneWidget);
    for (var second = 0; second < 150; second++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(notice.calls.length, greaterThan(6));
    expect(find.text("The server couldn't be reached."), findsOneWidget);
    expect(controller.state.channelId, isNull);
    await unmount(tester);
  });

  testWidgets('leaving the channel drops the waiting join', (tester) async {
    final notice = _Notice(mode: 'always', acknowledged: true)..away = true;
    final controller = await open(tester, notice);
    await settle(tester);
    expect(find.text(away), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    notice.away = false;
    await tester.pump(const Duration(minutes: 1));
    expect(controller.state.channelId, isNull);
    harness.container.dispose();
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
