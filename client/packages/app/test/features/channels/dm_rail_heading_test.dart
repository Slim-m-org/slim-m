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

Finder get _plus => find.bySemanticsLabel('New group message');

void main() {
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
      expect(find.text('3 unread'), findsOneWidget);
      expect(
        tester.getSemantics(dmHeading),
        matchesSemantics(
          label: 'Direct messages, 3 unread not listed',
          hint: 'Show all',
          isButton: true,
          hasTapAction: true,
        ),
      );
    });
    handle.dispose();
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
