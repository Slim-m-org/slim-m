// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join whose checks take a second still connects for somebody who is looking at the channel.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_text_tab.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/transcription_notice.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

final _shut = StateProvider<bool>((ref) => false);

const _resumed = [AppLifecycleState.resumed];
const _inactive = [AppLifecycleState.inactive];
const _hidden = [AppLifecycleState.inactive, AppLifecycleState.hidden];

/// The notice takes [delay] to read, and is owed when [owed].
http.Client _slow(
  Duration delay, {
  bool owed = false,
  Duration roster = Duration.zero,
}) {
  final base = voiceApi();
  return MockClient((request) async {
    if (request.url.path == '/voice/transcription-notice') {
      if (request.method != 'GET') {
        await Future<void>.delayed(const Duration(seconds: 1));
        return http.Response('', 204);
      }
      await Future<void>.delayed(delay);
      return http.Response(
        jsonEncode({
          'mode': owed ? 'always' : 'on_request',
          'acknowledged': !owed,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.url.path.endsWith('/voice/roster')) {
      await Future<void>.delayed(roster);
    }
    return base.send(request).then(http.Response.fromStream);
  });
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void walk(WidgetTester tester, List<AppLifecycleState> states) {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<VoiceController> open(
    WidgetTester tester, {
    required Size size,
    required bool mobile,
    bool chat = false,
    bool owed = false,
    bool isDm = false,
    String? inCall,
    Duration delay = const Duration(seconds: 2),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    walk(tester, _resumed);
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      _slow(delay, owed: owed, roster: isDm ? delay : Duration.zero),
      extraOverrides: [
        mobileLifecycleHostProvider.overrideWithValue(mobile),
        gateCoversPageProvider.overrideWith((ref) => ref.watch(_shut)),
      ],
    );
    if (inCall != null) {
      await controller.join(inCall);
      session.emitState(VoiceSessionState.connected);
    }
    harness.container.read(voiceChatPaneVisibleProvider.notifier).state = chat;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: VoiceScreen(channelId: 'channel-1', isDm: isDm),
          ),
        ),
      ),
    );
    await settle(tester);
    return controller;
  }

  Future<String?> end(WidgetTester tester, VoiceController controller) async {
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    final channel = controller.state.channelId;
    walk(tester, const [AppLifecycleState.inactive, ..._resumed]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    harness.container.dispose();
    return channel;
  }

  for (final (what, mobile, size, states) in [
    ('inactive phone', true, const Size(390, 800), _inactive),
    ('unfocused desktop window', false, const Size(1200, 900), _inactive),
    ('minimised desktop window', false, const Size(1200, 900), _hidden),
  ]) {
    testWidgets('$what: the join goes through', (tester) async {
      final controller = await open(tester, size: size, mobile: mobile);
      walk(tester, states);
      expect(await end(tester, controller), 'channel-1');
    });
  }

  for (final size in const [Size(1200, 900), Size(800, 900), Size(390, 800)]) {
    testWidgets('chat left open at ${size.width}: the join goes through', (
      tester,
    ) async {
      final controller = await open(
        tester,
        size: size,
        mobile: false,
        chat: true,
      );
      expect(await end(tester, controller), 'channel-1');
    });

    testWidgets('chat opened while connecting at ${size.width}: it joins', (
      tester,
    ) async {
      final controller = await open(tester, size: size, mobile: false);
      harness.container.read(voiceChatPaneVisibleProvider.notifier).state =
          true;
      await settle(tester);
      expect(await end(tester, controller), 'channel-1');
    });
  }

  for (final size in const [Size(1200, 900), Size(800, 900), Size(390, 800)]) {
    testWidgets('a DM call at ${size.width} joins, a chat pane open before', (
      tester,
    ) async {
      final controller = await open(
        tester,
        size: size,
        mobile: false,
        chat: true,
        isDm: true,
      );
      expect(controller.state.channelId, isNull);
      expect(await end(tester, controller), 'channel-1');
    });
  }

  testWidgets('a menu or list opened meanwhile takes no press back', (
    tester,
  ) async {
    final controller = await open(
      tester,
      size: const Size(390, 800),
      mobile: true,
    );
    harness.container.read(pageCoversProvider.notifier).state++;
    expect(await end(tester, controller), 'channel-1');
  });

  testWidgets('an app shut meanwhile joins nothing', (tester) async {
    final controller = await open(
      tester,
      size: const Size(390, 800),
      mobile: true,
    );
    harness.container.read(_shut.notifier).state = true;
    expect(await end(tester, controller), isNull);
  });

  for (final wait in const [1, 3]) {
    testWidgets('Join in the notice pressed after $wait s joins', (
      tester,
    ) async {
      final controller = await open(
        tester,
        size: const Size(390, 800),
        mobile: true,
        owed: true,
        delay: const Duration(milliseconds: 50),
      );
      await tester.pump(Duration(seconds: wait));
      expect(controller.state.channelId, isNull);
      await tester.tap(find.byKey(transcriptionNoticeJoinKey));
      await settle(tester);
      expect(await end(tester, controller), 'channel-1');
    });
  }

  for (final mobile in const [true, false]) {
    testWidgets('a switch between calls goes through, mobile $mobile', (
      tester,
    ) async {
      final controller = await open(
        tester,
        size: const Size(1200, 900),
        mobile: mobile,
        inCall: 'channel-2',
      );
      await tester.tap(find.text('Switch to this call'));
      await settle(tester);
      walk(tester, _inactive);
      expect(await end(tester, controller), 'channel-1');
    });
  }
}
