// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The player's choice menus follow the session, a new revision re-reads it, and the stage card steps aside.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/widgets/watch_session_bar.dart';
import 'package:slimm_design_system/design_system.dart';
import '../../support/call_screen_phone_harness.dart';
import 'package:slimm_app/src/features/voice/providers/player_seek.dart'
    show seekHoldTimeout;
import '../../support/watch_player_rig.dart';
import '../settings/home_shell_harness.dart' show teardown;

void main() {
  group('choice menus', () {
    testWidgets('the session options replace the registered ones', (
      tester,
    ) async {
      final rig = await pumpPlayerDock(tester);
      await tester.tap(find.byTooltip('Captions'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Next track'), findsNothing);
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Francais'), findsOneWidget);
      final check = tester.getRect(find.byIcon(AppIcons.check));
      expect(
        check.center.dy,
        closeTo(tester.getRect(find.text("English")).center.dy, 0.5),
      );

      await tester.tap(find.text('Francais'));
      await tester.pump();
      expect(rig.uses, [('jf-captions', 's2')]);

      await tester.tap(find.byTooltip('Captions'));
      await tester.pump();
      await tester.pump();
      expect(
        tester.getRect(find.byIcon(AppIcons.check)).center.dy,
        closeTo(tester.getRect(find.text('English')).center.dy, 0.5),
        reason: 'the check stays with the session until it confirms',
      );

      rig.session = playerSession(revision: 2, selected: 's2');
      rig.events.add(
        const api.WatchTick(
          channelId: 'call-1',
          botUserId: 'jelly',
          ended: false,
          itemId: 'item-1',
          playing: false,
          positionMs: 5025000,
          sampledAtMs: 13000,
          epoch: 1,
          revision: 2,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('Captions'));
      await tester.pump();
      await tester.pump();
      expect(
        tester.getRect(find.byIcon(AppIcons.check)).center.dy,
        closeTo(tester.getRect(find.text('Francais')).center.dy, 0.5),
      );
      await drainUses(tester);
    });

    testWidgets('a long list scrolls inside the window', (tester) async {
      await pumpPlayerDock(
        tester,
        height: 360,
        session: playerSession(
          tracks: [
            for (var i = 0; i < 60; i++) {'id': 't$i', 'label': 'Track $i'},
          ],
          selected: 't0',
        ),
      );
      await tester.tap(find.byTooltip('Captions'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
        find.text('Track 59'),
        find.text('Track 0'),
        const Offset(0, -100),
      );
      expect(find.text('Track 59'), findsOneWidget);
    });
  });

  testWidgets('a pick on a bot without a player keeps its tick', (
    tester,
  ) async {
    await pumpPlayerDock(tester, session: playerSession(player: false));
    await tester.tap(find.byTooltip('Captions'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Next track'));
    await tester.pump(seekHoldTimeout + const Duration(seconds: 1));
    await tester.tap(find.byTooltip('Captions'));
    await tester.pump();
    await tester.pump();
    expect(find.byIcon(AppIcons.check), findsOneWidget);
    await drainUses(tester);
  });

  testWidgets('a new revision re-reads the session', (tester) async {
    final rig = await pumpPlayerDock(tester);
    final before = rig.reads;
    rig.session = playerSession(revision: 2, title: 'Another Film');
    rig.events.add(
      const api.WatchTick(
        channelId: 'call-1',
        botUserId: 'jelly',
        ended: false,
        itemId: 'item-1',
        playing: false,
        positionMs: 5025000,
        sampledAtMs: 13000,
        epoch: 1,
        revision: 2,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(rig.reads, before + 1);
    expect(find.text('Another Film'), findsOneWidget);
  });

  testWidgets('the stage card steps aside for a dock that has the player', (
    tester,
  ) async {
    final s = await pumpCallScreen(
      tester,
      const Size(1280, 800),
      watchSession: playerSession(),
      bot: playerBot,
      overrides: [membersWithBot],
    );
    expect(playerSlider, findsOneWidget);
    expect(find.byKey(WatchSessionBar.progressFillKey), findsNothing);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('the stage card stays where the dock has no player', (
    tester,
  ) async {
    final s = await pumpCallScreen(
      tester,
      const Size(1280, 800),
      watchSession: playerSession(player: false),
      bot: playerBot,
      overrides: [membersWithBot],
    );
    expect(playerSlider, findsNothing);
    expect(find.byKey(WatchSessionBar.progressFillKey), findsOneWidget);
    await teardown(tester, s.container, s.db);
  });
}

String formatMs(int ms) {
  final d = Duration(milliseconds: ms);
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  final m = (d.inMinutes % 60).toString().padLeft(2, '0');
  return '${d.inHours}:$m:$s';
}
