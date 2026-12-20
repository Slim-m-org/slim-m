// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The movie player in the call dock, wide and phone, playing with the
/// captions menu open and paused. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1; otherwise this asserts every shape lays out without
/// overflow.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_app/src/features/voice/widgets/watch_seek_row.dart';

import '../../support/call_screen_phone_harness.dart';
import '../../ui_snapshot_support.dart';
import '../settings/home_shell_harness.dart' show teardown;

const _bot = api.ChannelBotUi(
  botUserId: 'jelly',
  botUsername: 'jellyfin',
  botDisplayName: 'Jellyfin',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'jf-back', label: 'Back 30s', icon: 'skip_previous'),
    api.BotUiEntry(id: 'jf-play', label: 'Play or pause', icon: 'pause'),
    api.BotUiEntry(id: 'jf-next', label: 'Next episode', icon: 'skip_next'),
    api.BotUiEntry(id: 'jf-stop', label: 'Stop', icon: 'stop'),
    api.BotUiEntry(id: 'jf-captions', label: 'Captions', icon: 'captions'),
    api.BotUiEntry(id: 'jf-audio', label: 'Audio', icon: 'volume'),
    api.BotUiEntry(id: 'jf-quality', label: 'Quality', icon: 'settings'),
  ],
);

Map<String, Object?> _session({required bool playing}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return {
    'channel_id': callChannelId,
    'bot_user_id': 'jelly',
    'item_id': 'item-1',
    'title': 'The Long Way Home (2019)',
    'duration_ms': 7425000,
    'playing': playing,
    'position_ms': 2710000,
    'sampled_at_ms': now,
    'epoch': 1,
    'revision': 1,
    'ttl_ms': 3600000,
    'server_time_ms': now,
    'player': {
      'seek_control_id': 'jf-seek',
      'hidden_control_ids': ['jf-back'],
      'choices': [
        {
          'control_id': 'jf-captions',
          'selected_id': 's1',
          'options': [
            {'id': 'off', 'label': 'Off'},
            {'id': 's1', 'label': 'English'},
            {'id': 's2', 'label': 'English (SDH)'},
            {'id': 's3', 'label': 'Francais'},
          ],
        },
      ],
    },
  };
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });

  const sizes = {
    'wide': Size(1280, 800),
    'narrow': Size(700, 700),
    'phone': Size(390, 844),
  };
  for (final entry in sizes.entries) {
    for (final playing in const [true, false]) {
      final name = 'player-${entry.key}-${playing ? 'captions' : 'paused'}';
      testWidgets('player dock $name', (tester) async {
        final s = await pumpCallScreen(
          tester,
          entry.value,
          watchSession: _session(playing: playing),
          bot: _bot,
          overrides: [
            membersProvider.overrideWith(
              (ref) async => const [
                api.UserProfile(
                  id: 'jelly',
                  username: 'jellyfin',
                  displayName: 'Jellyfin',
                  createdAt: 0,
                  isBot: true,
                ),
              ],
            ),
          ],
        );
        expect(find.byKey(WatchSeekRow.sliderKey), findsOneWidget);
        if (playing) {
          await tester.tap(find.byTooltip('Captions'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        }
        await writeSnapshot(tester, name);
        expect(tester.takeException(), isNull);
        await teardown(tester, s.container, s.db);
      });
    }
  }
}
