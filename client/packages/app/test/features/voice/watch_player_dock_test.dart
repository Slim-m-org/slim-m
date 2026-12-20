// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call dock as a movie player: title, chips, jumps and the seek row.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import '../../support/watch_player_rig.dart';

void main() {
  testWidgets('a seekable film turns the group into a player', (tester) async {
    await pumpPlayerDock(tester);
    expect(find.text('A Film'), findsOneWidget);
    expect(find.text('Jellyfin'), findsOneWidget);
    expect(find.byTooltip('Back 30s'), findsNothing, reason: 'hidden control');
    expect(find.byTooltip('Stop'), findsOneWidget);
    final play = tester.getRect(find.byTooltip('Play or pause'));
    final back = tester.getRect(find.byTooltip('Back 10 seconds'));
    final forward = tester.getRect(find.byTooltip('Forward 10 seconds'));
    final stop = tester.getRect(find.byTooltip('Stop'));
    expect(back.left, greaterThanOrEqualTo(play.right));
    expect(forward.left, greaterThanOrEqualTo(back.right));
    expect(stop.left, greaterThanOrEqualTo(forward.right));
    expect(find.text('1:23:45'), findsOneWidget);
    expect(find.text('2:00:00'), findsOneWidget);
    expect(seekValue(tester), '1:23:45');
    final bar = tester.getRect(playerSlider);
    expect(bar.left, greaterThan(forward.right), reason: 'bar after the jumps');
    expect(bar.right, lessThan(stop.left), reason: 'bar before the choices');
    expect(bar.width, greaterThan(200));
    final title = tester.getRect(find.text('A Film'));
    expect(title.bottom, lessThanOrEqualTo(bar.top));
    expect(tester.getSize(find.byKey(dockKey)).height, lessThanOrEqualTo(64));
  });

  testWidgets('a narrow pane puts the film over one line of chips', (
    tester,
  ) async {
    await pumpPlayerDock(tester, width: 620, paneWidth: 420);
    expect(tester.takeException(), isNull);
    final bar = tester.getRect(playerSlider);
    final play = tester.getRect(find.byTooltip('Play or pause'));
    final stop = tester.getRect(find.byTooltip('Stop'));
    expect(play.top, greaterThanOrEqualTo(bar.bottom));
    expect(stop.center.dy, play.center.dy);
    expect(bar.width, greaterThan(200));
  });

  testWidgets('the slider reads as a slider whose value is the time', (
    tester,
  ) async {
    await pumpPlayerDock(tester);
    final handle = tester.ensureSemantics();
    final node = tester.getSemantics(find.bySemanticsLabel('Seek').last);
    expect(node.value, '1:23:45');
    expect(node.flagsCollection.isSlider, isTrue);
    expect(node.increasedValue, '1:23:55');
    expect(node.decreasedValue, '1:23:35');
    handle.dispose();
  });

  testWidgets('without a seek control the group stays as it was', (
    tester,
  ) async {
    await pumpPlayerDock(tester, session: playerSession(player: false));
    expect(find.byTooltip('Back 30s'), findsOneWidget);
    expect(find.byTooltip('Back 10 seconds'), findsNothing);
    expect(playerSlider, findsNothing);
    expect(find.text('A Film'), findsNothing);
  });

  testWidgets('a phone width stacks the player at the touch floor', (
    tester,
  ) async {
    await pumpPlayerDock(tester, width: 360, height: 700);
    expect(tester.takeException(), isNull);
    for (final label in ['Back 10 seconds', 'Forward 10 seconds', 'Stop']) {
      final rect = tester.getRect(find.byTooltip(label));
      expect(
        rect.height,
        greaterThanOrEqualTo(AppSizes.rowTouch),
        reason: label,
      );
      expect(
        rect.width,
        greaterThanOrEqualTo(AppSizes.rowTouch),
        reason: label,
      );
    }
    expect(tester.getRect(playerSlider).right, lessThanOrEqualTo(360));
    expect(
      tester.getCenter(find.text('A Film')).dy,
      closeTo(tester.getCenter(find.text('Jellyfin')).dy, 2),
      reason: 'the title shares its line with the bot',
    );
  });

  testWidgets('ten quick presses on forward are one seek to the sum', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    for (var i = 0; i < 10; i++) {
      await tester.tap(find.byTooltip('Forward 10 seconds'));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(rig.seeks, isEmpty, reason: 'nothing before the last press settles');
    expect(seekValue(tester), '1:25:25', reason: 'the bar moved at once');
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [5025000 + 100000]);
    await drainUses(tester);
  });

  testWidgets('back clamps at the start and works while paused', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(
      tester,
      session: playerSession(position: 15000),
    );
    await tester.tap(find.byTooltip('Back 10 seconds'));
    await tester.tap(find.byTooltip('Back 10 seconds'));
    await tester.tap(find.byTooltip('Back 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [0]);
    await drainUses(tester);
  });

  testWidgets('a drag shows its target and sends one seek on release', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    final rect = tester.getRect(playerSlider);
    final gesture = await tester.startGesture(rect.center);
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    final shown = seekValue(tester);
    expect(shown, isNot('1:23:45'));
    expect(rig.seeks, isEmpty);
    await gesture.up();
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, hasLength(1));
    expect(
      formatMs(rig.seeks.single),
      shown,
      reason: 'the release sends what the bar showed',
    );
    await drainUses(tester);
  });

  testWidgets('a click on the track seeks there and arrows move 10 seconds', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    final rect = tester.getRect(playerSlider);
    await tester.tapAt(Offset(rect.left + rect.width * 0.9, rect.center.dy));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, hasLength(1));
    expect(rig.seeks.single, greaterThan(6000000));
    final clicked = rig.seeks.single;
    await focusSlider(tester);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 20));
    }
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [clicked, clicked + 30000]);
    await drainUses(tester);
  });

  testWidgets('the bar holds the target until a newer epoch, or 6 seconds', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(seekValue(tester), '1:23:55');

    rig.session = playerSession(epoch: 2, position: 5035000);
    rig.events.add(
      const api.WatchTick(
        channelId: 'call-1',
        botUserId: 'jelly',
        ended: false,
        itemId: 'item-1',
        playing: false,
        positionMs: 5035000,
        sampledAtMs: 13000,
        epoch: 2,
        revision: 1,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(seekValue(tester), '1:23:55');
    expect(
      find.text('1:23:55'),
      findsOneWidget,
      reason: 'the session now says it',
    );

    await tester.tap(find.byTooltip('Back 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(seekValue(tester), '1:23:45');
    rig.clock = rig.clock.add(const Duration(seconds: 7));
    await pastMs(tester, const Duration(seconds: 2));
    expect(seekValue(tester), '1:23:55', reason: 'falls back to the session');
    await drainUses(tester);
  });

  testWidgets('the late answer to an earlier seek does not pull the bar back', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byTooltip('Forward 10 seconds'));
    }
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [5035000, 5065000]);

    rig.session = playerSession(epoch: 2, position: 5035000);
    rig.events.add(
      const api.WatchTick(
        channelId: 'call-1',
        botUserId: 'jelly',
        ended: false,
        itemId: 'item-1',
        playing: false,
        positionMs: 5035000,
        sampledAtMs: 13000,
        epoch: 2,
        revision: 1,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(seekValue(tester), '1:24:25');
    await drainUses(tester);
  });

  testWidgets('a refused seek says why with a retry, never a snack bar', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    rig.answer = 403;
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);
    rig.answer = 200;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(rig.seeks, [5035000, 5035000]);
    await drainUses(tester);
  });

  testWidgets('the next episode starts from its own position', (tester) async {
    final rig = await pumpPlayerDock(tester);
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [5035000]);

    rig.session = playerSession(itemId: 'item-2', epoch: 2, position: 0);
    rig.events.add(
      const api.WatchTick(
        channelId: 'call-1',
        botUserId: 'jelly',
        ended: false,
        itemId: 'item-2',
        playing: false,
        positionMs: 0,
        sampledAtMs: 12000,
        epoch: 2,
        revision: 2,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(seekValue(tester), '0:00', reason: 'the old target is dropped');
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, [5035000, 10000]);
    await drainUses(tester);
  });

  testWidgets('a press still goes out when the dock leaves at once', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester);
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: rig.container,
        child: const SizedBox(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(rig.seeks, [5035000]);
    await drainUses(tester);
  });

  testWidgets('an offline bot gets no seek from the slider or the jumps', (
    tester,
  ) async {
    final rig = await pumpPlayerDock(tester, offline: true);
    await tester.tap(find.byTooltip('Forward 10 seconds'));
    await tester.tapAt(tester.getCenter(playerSlider));
    await pastMs(tester, const Duration(milliseconds: 400));
    expect(rig.seeks, isEmpty);
    expect(tester.widget<AppSlider>(playerSlider).onChanged, isNull);
  });
}

String formatMs(int ms) {
  final d = Duration(milliseconds: ms);
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  final m = (d.inMinutes % 60).toString().padLeft(2, '0');
  return '${d.inHours}:$m:$s';
}
