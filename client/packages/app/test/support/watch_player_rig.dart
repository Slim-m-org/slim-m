// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shared rig for the call dock's movie player tests: a session, a bot, and a
/// dock pumped over a fake server that records every seek and control use.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart'
    show botUiUseTimeout;
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/widgets/bot_call_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/watch_seek_row.dart';
import 'package:slimm_app/src/features/voice/widgets/watch_session_bar.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const playerBot = api.ChannelBotUi(
  botUserId: 'jelly',
  botUsername: 'jellyfin',
  botDisplayName: 'Jellyfin',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'jf-back', label: 'Back 30s', icon: 'skip_previous'),
    api.BotUiEntry(id: 'jf-play', label: 'Play or pause', icon: 'pause'),
    api.BotUiEntry(id: 'jf-stop', label: 'Stop', icon: 'stop'),
    api.BotUiEntry(
      id: 'jf-captions',
      label: 'Captions',
      icon: 'captions',
      options: [api.BotUiOption(id: 'next', label: 'Next track')],
    ),
  ],
);

final membersWithBot = membersProvider.overrideWith(
  (ref) async => const [
    api.UserProfile(
      id: 'jelly',
      username: 'jellyfin',
      displayName: 'Jellyfin',
      createdAt: 0,
      isBot: true,
    ),
  ],
);

const playerTracks = [
  {'id': 'off', 'label': 'Off'},
  {'id': 's1', 'label': 'English'},
  {'id': 's2', 'label': 'Francais'},
];

Map<String, Object?> playerSession({
  int epoch = 1,
  int revision = 1,
  int position = 5025000,
  String title = 'A Film',
  String itemId = 'item-1',
  String? selected = 's1',
  List<Map<String, String>> tracks = playerTracks,
  bool player = true,
}) => {
  'channel_id': 'call-1',
  'bot_user_id': 'jelly',
  'item_id': itemId,
  'title': title,
  'duration_ms': 7200000,
  'playing': false,
  'position_ms': position,
  'sampled_at_ms': 12000,
  'epoch': epoch,
  'revision': revision,
  'ttl_ms': 3600000,
  'server_time_ms': 12000,
  if (player)
    'player': {
      'seek_control_id': 'jf-seek',
      'hidden_control_ids': ['jf-back'],
      'choices': [
        {
          'control_id': 'jf-captions',
          'selected_id': selected,
          'options': tracks,
        },
      ],
    },
};

class PlayerRig {
  PlayerRig(this.events, this.container, this.seeks, this.uses);

  final StreamController<api.ServerEvent> events;
  final ProviderContainer container;

  /// The target of every seek sent, in milliseconds.
  final List<int> seeks;

  /// Every other control use: (entry id, option id).
  final List<(String, String?)> uses;
  Map<String, Object?> session = {};
  int reads = 0;
  DateTime clock = DateTime.fromMillisecondsSinceEpoch(12000);
  int answer = 200;
}

Future<PlayerRig> pumpPlayerDock(
  WidgetTester tester, {
  Map<String, Object?>? session,
  double width = 800,
  double height = 600,
  double? paneWidth,
  bool withBar = false,
  bool offline = false,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final seeks = <int>[];
  final uses = <(String, String?)>[];
  late final PlayerRig rig;
  final container = ProviderContainer(
    overrides: [
      liveEventsProvider.overrideWithValue(events.stream),
      watchClockProvider.overrideWithValue(() => rig.clock),
      apiProvider.overrideWith((ref) {
        final client = testApi(
          (http.Request request) async {
            if (request.method == 'POST') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              if (body['entry_id'] == 'jf-seek') {
                seeks.add(int.parse(body['option_id'] as String));
              } else {
                uses.add((
                  body['entry_id'] as String,
                  body['option_id'] as String?,
                ));
              }
              return http.Response(
                jsonEncode({'id': body['id'], 'created_at': 1}),
                rig.answer,
                headers: {'content-type': 'application/json'},
              );
            }
            rig.reads++;
            return http.Response(
              jsonEncode(rig.session),
              200,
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
  rig = PlayerRig(events, container, seeks, uses)
    ..session = session ?? playerSession();
  addTearDown(container.dispose);
  container.listen(watchRoomProvider('call-1'), (_, _) {});
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: paneWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (withBar) const WatchSessionBar(channelId: 'call-1'),
                  BotCallControls(
                    key: dockKey,
                    channelId: 'call-1',
                    groups: botCallGroups(
                      [
                        if (offline)
                          api.ChannelBotUi(
                            botUserId: playerBot.botUserId,
                            botUsername: playerBot.botUsername,
                            botDisplayName: playerBot.botDisplayName,
                            messageMenu: const [],
                            callControls: playerBot.callControls,
                            offline: true,
                          )
                        else
                          playerBot,
                      ],
                      {'me', 'jelly'},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return rig;
}

const dockKey = Key('player-dock');

Finder get playerSlider => find.byKey(WatchSeekRow.sliderKey);

String seekValue(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(WatchSeekRow.elapsedKey)).data!;

Future<void> focusSlider(WidgetTester tester) async {
  final slider = tester.element(playerSlider);
  for (var i = 0; i < 30; i++) {
    final focus = FocusManager.instance.primaryFocus?.context;
    var inside = false;
    focus?.visitAncestorElements((e) => !(inside = e == slider));
    if (inside) return;
    FocusScope.of(slider).nextFocus();
    await tester.pump();
  }
  fail('the slider never took focus');
}

/// Lets a use that no bot answers time out, so no timer outlives the test.
Future<void> drainUses(WidgetTester tester) =>
    tester.pump(botUiUseTimeout + const Duration(seconds: 1));

Future<void> pastMs(WidgetTester tester, Duration d) async {
  await tester.pump(d);
  await tester.pump();
}
