// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's controls in a call: shown only while that bot is on the call, sent
/// as an interaction, and reporting a refusal or silence as a persistent line.
/// See docs/decisions/0045-bot-contributed-ui.md.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/voice/widgets/bot_call_controls.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _jellyfin = api.ChannelBotUi(
  botUserId: 'jelly',
  botUsername: 'jellyfin',
  botDisplayName: 'Jellyfin',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'prev', label: 'Previous', icon: 'skip_previous'),
    api.BotUiEntry(id: 'pause', label: 'Pause', icon: 'pause'),
    api.BotUiEntry(id: 'skip', label: 'Skip', icon: 'skip_next'),
    api.BotUiEntry(id: 'stop', label: 'Stop', icon: 'stop'),
  ],
);

const _withQuality = api.ChannelBotUi(
  botUserId: 'jelly',
  botUsername: 'jellyfin',
  botDisplayName: 'Jellyfin',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'pause', label: 'Pause', icon: 'pause'),
    api.BotUiEntry(
      id: 'quality',
      label: 'Quality',
      icon: 'settings',
      options: [
        api.BotUiOption(id: 'low', label: 'Low 480p'),
        api.BotUiOption(id: 'high', label: 'High 1080p'),
      ],
    ),
  ],
);

const _quiet = api.ChannelBotUi(
  botUserId: 'quiet',
  botUsername: 'quiet',
  botDisplayName: 'Quiet',
  messageMenu: [api.BotUiEntry(id: 'x', label: 'X')],
  callControls: [],
);

Future<
  ({ProviderContainer container, StreamController<api.ServerEvent> events})
>
_pump(
  WidgetTester tester,
  List<Map<String, dynamic>> requests, {
  double width = 360,
  int status = 200,
  List<api.ChannelBotUi> bots = const [_jellyfin, _quiet],
}) async {
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final container = ProviderContainer(
    overrides: [
      liveEventsProvider.overrideWithValue(events.stream),
      apiProvider.overrideWith((ref) {
        final client = testApi(
          (request) async {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response(
              jsonEncode({'id': requests.last['id'], 'created_at': 1}),
              status,
              headers: {'content-type': 'application/json'},
            );
          },
          session: api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'u1',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 4102444800000,
            ),
          ),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(container.dispose);
  container.read(botUiUsesProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: width,
              child: BotCallControls(
                channelId: 'call-1',
                groups: botCallGroups(bots, {'me', 'jelly', 'quiet'}),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return (container: container, events: events);
}

void main() {
  group('botCallGroups', () {
    test('only a bot that is on the call and offers controls is shown', () {
      expect(botCallGroups([_jellyfin, _quiet], {'me', 'jelly'}), hasLength(1));
      expect(botCallGroups([_jellyfin, _quiet], {'me', 'quiet'}), isEmpty);
      expect(botCallGroups([_jellyfin], <String>{}), isEmpty);
    });
  });

  for (final (name, ellipsized) in [
    ('YouTube', false),
    ('A Very Long Bot Display Name That Keeps Going', true),
  ]) {
    testWidgets('a wide row ${ellipsized ? 'cuts' : 'keeps'} "$name"', (
      tester,
    ) async {
      final bot = api.ChannelBotUi(
        botUserId: 'jelly',
        botUsername: 'named',
        botDisplayName: name,
        messageMenu: const [],
        callControls: _jellyfin.callControls,
      );
      await _pump(tester, [], width: 700, bots: [bot]);
      final text = tester.renderObject<RenderParagraph>(find.text(name));
      expect(text.didExceedMaxLines, ellipsized);
    });
  }

  testWidgets('controls sit under the bot name and badge', (tester) async {
    await _pump(tester, []);
    expect(find.text('Jellyfin'), findsOneWidget);
    expect(find.text('BOT'), findsOneWidget);
    for (final label in ['Previous', 'Pause', 'Skip', 'Stop']) {
      expect(find.byTooltip(label), findsOneWidget);
      expect(find.text(label), findsNothing, reason: 'icon chips');
    }
    expect(find.byIcon(AppIcons.pause), findsOneWidget);
    expect(find.text('Quiet'), findsNothing);
  });

  testWidgets(
    'a captions control draws its own glyph and an unknown name a fallback',
    (tester) async {
      const subtitled = api.ChannelBotUi(
        botUserId: 'jelly',
        botUsername: 'jellyfin',
        botDisplayName: 'Jellyfin',
        messageMenu: [],
        callControls: [
          api.BotUiEntry(id: 'cc', label: 'Captions', icon: 'captions'),
          api.BotUiEntry(id: 'odd', label: 'Odd', icon: 'skull'),
        ],
      );
      await _pump(tester, [], bots: [subtitled]);
      expect(find.byIcon(AppIcons.callCaptions), findsOneWidget);
      expect(find.byIcon(AppIcons.callControl), findsOneWidget);
    },
  );

  testWidgets('an offline bot dims its controls and a tap sends nothing', (
    tester,
  ) async {
    final requests = <Map<String, dynamic>>[];
    const offline = api.ChannelBotUi(
      botUserId: 'jelly',
      botUsername: 'jellyfin',
      botDisplayName: 'Jellyfin',
      messageMenu: [],
      callControls: [
        api.BotUiEntry(id: 'pause', label: 'Pause', icon: 'pause'),
      ],
      offline: true,
    );
    await _pump(tester, requests, bots: [offline]);
    expect(find.byTooltip('Pause - bot offline'), findsOneWidget);
    await tester.tap(find.byTooltip('Pause - bot offline'));
    await tester.pump();
    expect(requests, isEmpty);
  });

  testWidgets('a phone width wraps the row instead of overflowing', (
    tester,
  ) async {
    await _pump(tester, [], width: 240);
    expect(tester.takeException(), isNull);
    final strip = tester.getRect(find.byType(BotCallControls));
    final stop = tester.getRect(find.byTooltip('Stop'));
    expect(strip.width, lessThanOrEqualTo(240));
    expect(stop.right, lessThanOrEqualTo(strip.right));
    expect(
      stop.top,
      greaterThan(tester.getRect(find.byTooltip('Previous')).top),
      reason: 'four chips beside the name cannot share one 240 line',
    );
  });

  testWidgets('a press sends the control and clears when the bot answers', (
    tester,
  ) async {
    final requests = <Map<String, dynamic>>[];
    final h = await _pump(tester, requests);
    await tester.tap(find.byTooltip('Pause'));
    await tester.pump();

    expect(requests.single['surface'], 'call_control');
    expect(requests.single['entry_id'], 'pause');
    expect(requests.single.containsKey('message_id'), isFalse);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Skip'), findsOneWidget, reason: 'no reflow');

    h.events.add(
      api.InteractionAnswered(
        interactionId: requests.single['id'] as String,
        channelId: 'call-1',
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(AppErrorState), findsNothing);
  });

  testWidgets('a refused press says why, in place, and can be retried', (
    tester,
  ) async {
    final requests = <Map<String, dynamic>>[];
    await _pump(tester, requests, status: 403);
    await tester.tap(find.byTooltip('Skip'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(AppErrorState), findsOneWidget);
    expect(find.textContaining('need you to be on the call'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(requests.length, 2);
  });

  testWidgets('silence fails visibly after the timeout', (tester) async {
    await _pump(tester, []);
    await tester.tap(find.byTooltip('Stop'));
    await tester.pump();
    await tester.pump(botUiUseTimeout + const Duration(seconds: 1));
    expect(find.textContaining('did not answer'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(find.byType(AppErrorState), findsNothing);
  });

  group('a control that offers options', () {
    Future<void> answer(
      WidgetTester tester,
      StreamController<api.ServerEvent> events,
      List<Map<String, dynamic>> requests,
    ) async {
      events.add(
        api.InteractionAnswered(
          interactionId: requests.last['id'] as String,
          channelId: 'call-1',
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('an offline bot opens no options, by click or right-click', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final requests = <Map<String, dynamic>>[];
      const offlineQuality = api.ChannelBotUi(
        botUserId: 'jelly',
        botUsername: 'jellyfin',
        botDisplayName: 'Jellyfin',
        messageMenu: [],
        callControls: [
          api.BotUiEntry(
            id: 'quality',
            label: 'Quality',
            options: [api.BotUiOption(id: 'low', label: 'Low 480p')],
          ),
        ],
        offline: true,
      );
      await _pump(tester, requests, bots: const [offlineQuality]);
      final chip = find.byTooltip('Quality - bot offline');

      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.text('Low 480p'), findsNothing);
      await tester.tapAt(
        tester.getCenter(chip),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Low 480p'), findsNothing);
      expect(requests, isEmpty);
    });

    testWidgets('opens them and sends the one picked', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final requests = <Map<String, dynamic>>[];
      final h = await _pump(tester, requests, bots: const [_withQuality]);
      expect(find.byIcon(AppIcons.settings), findsOneWidget);

      await tester.tap(find.byTooltip('Quality'));
      await tester.pumpAndSettle();
      expect(requests, isEmpty, reason: 'opening the options is not a use');
      expect(find.byType(BottomSheet), findsNothing, reason: 'a menu here');
      await tester.tap(find.text('High 1080p'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(requests.single['entry_id'], 'quality');
      expect(requests.single['option_id'], 'high');
      expect(find.text('Low 480p'), findsNothing, reason: 'the menu closed');
      await answer(tester, h.events, requests);
    });

    testWidgets('opens them as a sheet on a phone', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final requests = <Map<String, dynamic>>[];
      final h = await _pump(tester, requests, bots: const [_withQuality]);

      await tester.tap(find.byTooltip('Quality'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(find.text('Low 480p'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(requests.single['option_id'], 'low');
      await answer(tester, h.events, requests);
    });

    testWidgets('a plain control beside it sends no option', (tester) async {
      final requests = <Map<String, dynamic>>[];
      final h = await _pump(tester, requests, bots: const [_withQuality]);
      await tester.tap(find.byTooltip('Pause'));
      await tester.pump();
      expect(requests.single.containsKey('option_id'), isFalse);
      await answer(tester, h.events, requests);
    });
  });

  testWidgets('on a phone the name sits above one row of chips', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, [], width: 320, bots: const [_jellyfin]);
    final name = tester.getRect(find.text('Jellyfin'));
    final tops = {
      for (final label in ['Previous', 'Pause', 'Skip', 'Stop'])
        tester.getRect(find.byTooltip(label)).top,
    };
    expect(tops, hasLength(1), reason: 'the chips share one line');
    expect(tops.single, greaterThanOrEqualTo(name.bottom));
  });
}
