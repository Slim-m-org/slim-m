// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's call tile says that it is a bot and whether it hears the call, at
/// every size the stage gives a tile. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/bot_in_call.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'ui_snapshot_support.dart';

VoiceParticipant _who(
  String name, {
  bool deafened = false,
  bool speaking = false,
  bool muted = false,
}) => VoiceParticipant(
  identity: 'user-$name',
  name: name,
  isSpeaking: speaking,
  isMuted: muted,
  isLocal: false,
  isScreenSharing: false,
  isDeafened: deafened,
);

final _bots = [
  _who('Recorder'),
  _who('Music', deafened: true, speaking: true),
  _who('A bot with a very long name', muted: true),
];

Widget _page(String theme, Size tile) => ProviderScope(
  overrides: [userProfileProvider.overrideWith((ref, id) async => null)],
  child: RepaintBoundary(
    key: snapshotBoundary,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: snapshotThemeData(theme),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: Wrap(
            spacing: AppSpacing.s8,
            runSpacing: AppSpacing.s8,
            children: [
              CallParticipantTile(
                participant: _who('Ada'),
                width: tile.width,
                height: tile.height,
              ),
              for (final bot in _bots)
                CallParticipantTile(
                  participant: bot,
                  isBot: true,
                  width: tile.width,
                  height: tile.height,
                ),
            ],
          ),
        ),
      ),
    ),
  ),
);

Finder _inTile(int bot, Finder what) => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is CallParticipantTile && w.participant == _bots[bot],
  ),
  matching: what,
);

void main() {
  setUpAll(loadRealFonts);

  for (final (label, screen, tile, words) in [
    ('desktop', const Size(1100, 500), const Size(320, 200), true),
    ('phone', const Size(390, 700), const Size(174, 120), true),
    ('smallest', const Size(390, 300), const Size(144, 90), false),
    ('short', const Size(390, 300), const Size(110, 72), false),
  ]) {
    testWidgets('a bot says so, and whether it hears, at $label', (
      tester,
    ) async {
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_page('dark', tile));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('BOT'), findsNWidgets(_bots.length));
      final hears = find.text(kBotHearsLabel);
      final glyph = find.byKey(hearsBadgeKey);
      for (final bot in [0, 2]) {
        expect(_inTile(bot, hears), words ? findsOneWidget : findsNothing);
        expect(_inTile(bot, glyph), words ? findsNothing : findsOneWidget);
      }
      expect(_inTile(1, hears), findsNothing);
      expect(_inTile(1, glyph), findsNothing);
      expect(_inTile(1, find.byKey(deafenedBadgeKey)), findsOneWidget);
      for (var bot = 0; bot < _bots.length; bot++) {
        final box = tester.getRect(_inTile(bot, find.byKey(callTileAvatarKey)));
        final tag = tester.getRect(_inTile(bot, find.text('BOT')));
        expect(box.overlaps(tag), isFalse, reason: 'the tag of bot $bot');
        for (final badge in tester.widgetList(
          _inTile(bot, find.byIcon(AppIcons.mic)),
        )) {
          final mark = tester.getRect(find.byWidget(badge)).inflate(5);
          expect(mark.overlaps(tag), isFalse, reason: 'a badge on bot $bot');
        }
      }
      await checkDarkThenLight(tester, (theme) => _page(theme, tile), (
        theme,
      ) async {
        await tester.pump(const Duration(milliseconds: 400));
        await writeSnapshot(tester, 'call-bot-tile-$label-$theme');
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('a screen reader hears what the tile shows', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_page('dark', const Size(320, 200)));
    await tester.pump();
    for (final label in [
      'Ada, microphone on',
      'Recorder, bot, microphone on, can hear this call',
      'Music, bot, microphone on, deafened, speaking',
    ]) {
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
    }
    semantics.dispose();
  });
}
