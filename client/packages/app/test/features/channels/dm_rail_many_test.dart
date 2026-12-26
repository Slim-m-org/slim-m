// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real shell with a hundred direct messages: the rail lists a few and
/// keeps the channels in reach, and the full list builds only what is near.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';

import '../../support/async_wait.dart';
import '../../support/dm_rail_harness.dart';
import '../../ui_snapshot_support.dart';

void main() {
  testWidgets('a hundred conversations leave five rows under their heading and '
      'the channels on screen', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(builtDmRows(), 5);
      expect(dmAsked.where((id) => id.startsWith('dm-')).length, 5);
      expect(dmHeading, findsOneWidget);
      expect(find.textContaining('unread'), findsNothing);
      expect(tester.getRect(find.text('general').first).bottom, lessThan(900));
      expect(
        tester.getRect(dmRow(newestDm)).top,
        lessThan(tester.getRect(dmRow(newestDm - 1)).top),
      );
    });
  });

  testWidgets('the full list builds and asks about only the rows near the '
      'viewport, and reaches the oldest', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      dmAsked.clear();
      await tester.tap(dmHeading);
      await dmFrames(tester);
      expect(_listedRows(), lessThan(30));
      expect(dmAsked.length, lessThan(30));

      final position = _listPosition(tester);
      position.jumpTo(position.maxScrollExtent);
      await dmFrames(tester);
      expect(_inList(dmName(0)), findsOneWidget);
      expect(dmAsked, contains('dm-0'));
    });
  });

  testWidgets('Tab walks every rail row in order', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final reached = <int>[];
      for (var press = 0; press < 60 && reached.length < 5; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
        final focused = focusedDmRow();
        if (focused != null && !reached.contains(focused)) reached.add(focused);
      }
      expect(reached, [for (var i = 0; i < 5; i++) newestDm - i]);
    });
  });

  testWidgets('a new message moves no row under a resting pointer, and moves '
      'it once the pointer leaves', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final top = tester.getRect(dmRow(newestDm));
      final third = tester.getRect(dmRow(newestDm - 2));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: top.center);
      await mouse.moveTo(third.center);
      await tester.pump();

      await sayInDm(fixture.container, 10);
      await dmFrames(tester);
      expect(tester.getRect(dmRow(newestDm)).top, top.top);
      expect(tester.getRect(dmRow(newestDm - 2)).top, third.top);
      expect(find.text(dmName(10)), findsNothing);

      await mouse.moveTo(const Offset(900, 400));
      await dmFrames(tester);
      expect(tester.getRect(dmRow(10)).top, top.top);
      await mouse.removePointer();
    });
  });

  testWidgets('a row with its menu open is not pushed out of the rail', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      await tester.longPress(dmRow(newestDm - 4));
      await dmFrames(tester);
      expect(find.text('Close DM'), findsOneWidget);
      for (var i = 0; i < 5; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(inRail(dmName(newestDm - 3)), findsNothing);
      expect(inRail(dmName(newestDm - 4)), findsOneWidget);
    });
  });

  testWidgets('a finger holds the order until it lifts', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(390, 844),
      route: '/channels',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final top = tester.getRect(dmRow(newestDm)).top;
      final finger = await tester.startGesture(
        tester.getCenter(dmRow(newestDm - 3)),
      );
      await sayInDm(fixture.container, 10);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(dmRow(newestDm)).top, top);
      expect(find.text(dmName(10)), findsNothing);

      await finger.cancel();
      await dmFrames(tester);
      expect(tester.getRect(dmRow(10)).top, top);
    });
  });

  testWidgets('keyboard focus stays on its conversation as the order changes', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      // The oldest listed one, which five newer messages would push out.
      for (var press = 0; press < 60 && focusedDmRow() != 95; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
      }
      for (var i = 0; i < 5; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(focusedDmRow(), 95);
    });
  });

  testWidgets('a row arriving above a scrolled rail leaves the channels where '
      'they were', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 420),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final position = railPosition(tester);
      final row = tester.getRect(dmRow(newestDm)).height;
      position.jumpTo(row * 3);
      await dmFrames(tester);
      final general = find.descendant(
        of: find.byKey(ChannelRail.surfaceKey),
        matching: find.text('general'),
      );
      final before = tester.getRect(general).top;

      // Twelve unread ones: the section grows by seven rows.
      for (var i = 0; i < 12; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(tester.getRect(general).top, before);
    });
  });

  testWidgets('an old one with a draft or a call starting stays listed', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(inRail(dmName(12)), findsNothing);
      expect(inRail(dmName(20)), findsNothing);
      await fixture.container.read(channelDraftsProvider).restored;
      fixture.container.read(channelDraftsProvider).save('dm-12', 'half');
      dmCalling = 'dm-20';
      dmLive.add(const api.VoiceActivityChanged(channelId: 'dm-20'));
      await dmFrames(tester);
      expect(inRail(dmName(12)), findsOneWidget);
      expect(inRail(dmName(20)), findsOneWidget);

      fixture.container.read(channelDraftsProvider).clear('dm-12');
      await dmFrames(tester);
      expect(inRail(dmName(12)), findsNothing);
    });
  });

  testWidgets('cycling goes through the listed conversations only', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/dm-${newestDm - 4}',
    );
    await withFixtureTeardown(tester, fixture, () async {
      final router = GoRouter.of(
        tester.element(find.byKey(ChannelRail.surfaceKey)),
      );
      String location() => router.routerDelegate.currentConfiguration.uri.path;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await waitUntil(
        tester,
        () => location() != '/channels/dm-${newestDm - 4}',
        reason: 'cycling went nowhere',
      );
      expect(location(), startsWith('/channels/c-'));
    });
  });

  testWidgets('a phone at 130 per cent lays a hundred out without overflow', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(360, 800),
      route: '/channels',
      textScaler: const TextScaler.linear(1.3),
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(tester.takeException(), isNull);
      final height = tester.getRect(dmRow(newestDm)).height;
      expect(tester.getRect(dmRow(newestDm - 1)).height, height);
      expect(builtDmRows(), 5);
    });
  });

  testWidgets('large text in a wide window keeps the heading readable', (
    tester,
  ) async {
    await tester.runAsync(loadRealFonts);
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
      textScaler: const TextScaler.linear(2),
    );
    await withFixtureTeardown(tester, fixture, () async {
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(ChannelRail.surfaceKey),
          matching: find.text('Direct messages'),
        ),
      );
      expect(label.didExceedMaxLines, isFalse);
    });
  });

  testWidgets('an old conversation opened from elsewhere is listed, learns of '
      'its call, and the drawer opens at it', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(390, 844),
      route: '/channels/dm-9',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(dmAsked, contains('dm-9'));

      tester.state<ScaffoldState>(drawerHolder).openDrawer();
      await dmFrames(tester);
      final shown = tester.getRect(
        find.descendant(
          of: find.byKey(ChannelRail.surfaceKey),
          matching: find.text(dmName(9)),
        ),
      );
      expect(shown.top, greaterThan(0));
      expect(shown.bottom, lessThan(844));
    });
  });
}

final _list = find.byKey(const ValueKey('all-messages-screen'));

Finder _inList(String text) =>
    find.descendant(of: _list, matching: find.text(text));

int _listedRows() => [
  for (var i = 0; i < dmCount; i++) i,
].where((i) => _inList(dmName(i)).evaluate().isNotEmpty).length;

ScrollPosition _listPosition(WidgetTester tester) =>
    Scrollable.of(tester.element(_inList(dmName(newestDm)))).position;
