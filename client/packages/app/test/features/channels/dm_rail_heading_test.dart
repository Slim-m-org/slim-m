// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "Direct messages" heading as the way to every conversation, the chosen
/// number of rows, and the setting that chooses it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/channels/providers/rail_width_preference.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/dm_rail_harness.dart';
import '../../ui_snapshot_support.dart';

const _desktop = Size(1280, 900);
const _phone = Size(390, 844);

String _location(WidgetTester tester) => GoRouter.of(
  tester.element(find.byKey(ChannelRail.surfaceKey).first),
).routerDelegate.currentConfiguration.last.matchedLocation;

final _screen = find.byKey(const ValueKey('all-messages-screen'));

Finder get _chevron => find.descendant(
  of: find.byKey(ChannelRail.surfaceKey),
  matching: find.byIcon(AppIcons.chevronRight),
);

Finder get _plus => find.bySemanticsLabel('New group message');

void main() {
  testWidgets('a chevron says the heading opens more only when some are left '
      'out', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: _phone,
      route: '/channels',
      count: 6,
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(_chevron, findsOneWidget);
      expect(
        tester.getRect(_chevron).left - tester.getRect(dmHeading).right,
        AppSpacing.s4,
      );
      await fixture.container
          .read(railDmRowsControllerProvider.notifier)
          .select(6);
      await dmFrames(tester);
      expect(_chevron, findsNothing);
    });
  });

  testWidgets('a narrow phone at 130 per cent keeps the whole count beside the '
      'add button', (tester) async {
    await tester.runAsync(loadRealFonts);
    final fixture = await pumpDmShell(
      tester,
      size: const Size(360, 800),
      route: '/channels',
      textScaler: const TextScaler.linear(1.3),
    );
    await withFixtureTeardown(tester, fixture, () async {
      for (var i = 0; i < 24; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(tester.takeException(), isNull);
      final count = find.text('12 more unread');
      expect(count, findsOneWidget);
      expect(
        tester.getRect(count).right,
        lessThanOrEqualTo(tester.getRect(_plus).left),
      );
      final name = tester.renderObject<RenderParagraph>(dmHeading);
      expect(name.didExceedMaxLines, isFalse);
    });
  });

  testWidgets('a chosen ten lists ten', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
      shownRows: 10,
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(builtDmRows(), 10);
    });
  });

  testWidgets('All lists every conversation, and the heading still opens the '
      'screen', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
      count: 20,
      shownRows: railDmRowsAll,
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(builtDmRows(20), 20);
      expect(_chevron, findsNothing);
      await tester.tap(dmHeading);
      await dmFrames(tester);
      expect(_screen, findsOneWidget);
    });
  });

  testWidgets('a number changed in the settings store redraws the rail', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(builtDmRows(), 5);
      await fixture.container
          .read(railDmRowsControllerProvider.notifier)
          .select(7);
      await dmFrames(tester);
      expect(builtDmRows(), 7);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(railDmRowsKey), 7);
    });
  });

  testWidgets('unread ones past the cap are counted on the heading', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.runAsync(loadRealFonts);
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(find.textContaining('unread'), findsNothing);
      for (var i = 0; i < 15; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(find.text('3 more unread'), findsOneWidget);
      // The default desktop rail has no room for both, and the words win.
      expect(_chevron, findsNothing);
      expect(
        tester.getSemantics(dmHeading),
        matchesSemantics(
          label: 'Direct messages, 3 more unread',
          hint: 'Show all',
          isButton: true,
          hasTapAction: true,
        ),
      );
    });
    handle.dispose();
  });

  testWidgets('the narrowest rail says plus, so the count is not read as a '
      'total', (tester) async {
    await tester.runAsync(loadRealFonts);
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      fixture.container
          .read(railWidthControllerProvider.notifier)
          .preview(railMinWidth);
      for (var i = 0; i < 24; i++) {
        await sayInDm(fixture.container, i);
      }
      await dmFrames(tester);
      expect(inRail('+12'), findsOneWidget);
      final name = tester.renderObject<RenderParagraph>(dmHeading);
      expect(name.didExceedMaxLines, isFalse);
    });
  });

  testWidgets('the heading is a button a keyboard reaches before the rows', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: _desktop,
      route: '/channels/c-general',
    );
    await withFixtureTeardown(tester, fixture, () async {
      var onHeading = false;
      for (var press = 0; press < 60 && !onHeading; press++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump(const Duration(milliseconds: 350));
        expect(focusedDmRow(), isNull, reason: 'a row came before the heading');
        final focused = FocusManager.instance.primaryFocus!.context!;
        onHeading = find
            .descendant(
              of: find.byElementPredicate((e) => e == focused),
              matching: find.text('Direct messages'),
            )
            .evaluate()
            .isNotEmpty;
      }
      expect(onHeading, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await dmFrames(tester);
      expect(_location(tester), '/messages');
      expect(_screen, findsOneWidget);
    });
  });

  testWidgets('on a phone the heading is a full touch target clear of the add '
      'button', (tester) async {
    final handle = tester.ensureSemantics();
    final fixture = await pumpDmShell(tester, size: _phone, route: '/channels');
    await withFixtureTeardown(tester, fixture, () async {
      final button = tester.getSemantics(dmHeading).rect;
      expect(button.height, greaterThanOrEqualTo(AppSizes.rowTouch));
      final heading = MatrixUtils.transformRect(
        tester.getSemantics(dmHeading).transform ?? Matrix4.identity(),
        button,
      );
      expect(heading.right, lessThanOrEqualTo(tester.getRect(_plus).left));
      final name = tester.renderObject<RenderParagraph>(dmHeading);
      expect(name.didExceedMaxLines, isFalse);
    });
    handle.dispose();
  });
}
