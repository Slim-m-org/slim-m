// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A turned phone takes the two-pane layout by width and keeps touch density
/// by pointer: law 2 of `docs/design/desktop-vs-mobile.md`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import '../voice/voice_snapshot_fixtures.dart';

const _turnedPhone = Size(956, 440);

Future<void> _withShell(
  WidgetTester tester,
  AppPointerKind pointer,
  Future<void> Function() body, {
  String route = '/channels/c-general',
  VoiceState? voice,
}) async {
  tester.view.physicalSize = _turnedPhone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      if (voice != null)
        voiceControllerProvider.overrideWith(
          (ref) => SnapshotVoiceController(ref, voice),
        ),
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      AppPointerInput(
        initial: pointer,
        child: UncontrolledProviderScope(
          container: fixture.container,
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            routerConfig: fixtureRouter(route),
            builder: appChromeBuilder,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await body();
  });
}

double _rowHeight(WidgetTester tester, String label) => tester
    .getSize(find.byWidgetPredicate((w) => w is AppListRow && w.label == label))
    .height;

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a finger gets touch rows and no keyboard hint', (tester) async {
    await _withShell(tester, AppPointerKind.touch, () async {
      expect(_rowHeight(tester, 'design'), AppSizes.rowTouch);
      expect(find.text('Ctrl'), findsNothing);

      await tester.tap(find.byKey(const Key('rail-search-trigger')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Esc'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the footer holds its four touch buttons in a call', (
    tester,
  ) async {
    await _withShell(
      tester,
      AppPointerKind.touch,
      () async => expect(tester.takeException(), isNull),
      route: '/channels/c-main',
      voice: const VoiceState(
        channelId: 'c-main',
        state: VoiceSessionState.connected,
        participants: [],
      ),
    );
  });

  testWidgets('a mouse at the same width gets pointer rows', (tester) async {
    await _withShell(tester, AppPointerKind.mouse, () async {
      expect(_rowHeight(tester, 'design'), AppSizes.rowPointer);
      expect(find.text('Ctrl'), findsOneWidget);
    });
  });

  testWidgets('the search field names the key that works on this system', (
    tester,
  ) async {
    await _withShell(tester, AppPointerKind.mouse, () async {
      expect(find.text('Cmd'), findsOneWidget);
      expect(find.text('Ctrl'), findsNothing);
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the rail keeps its place when the first finger lifts', (
    tester,
  ) async {
    await _withShell(tester, AppPointerKind.mouse, () async {
      double topRow() => tester
          .getTopLeft(
            find.byWidgetPredicate(
              (w) => w is AppListRow && w.label == 'Ada Lovelace',
            ),
          )
          .dy;
      final finger = await tester.startGesture(const Offset(120, 300));
      await finger.moveBy(const Offset(0, -30));
      await finger.moveBy(const Offset(0, -170));
      await tester.pump(const Duration(seconds: 1));
      final before = topRow();
      await finger.up(timeStamp: const Duration(seconds: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(_rowHeight(tester, 'design'), AppSizes.rowTouch);
      expect(topRow(), closeTo(before, 10));
    });
  });
}
