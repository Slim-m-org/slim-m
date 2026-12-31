// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// With the keyboard up on a phone, the call strip is a slim pill above the composer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_keyboard_pill.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import '../../ui_snapshot_support.dart';
import 'voice_controller_harness.dart';

Future<(FakeVoiceController, Future<void> Function())> _pump(
  WidgetTester tester, {
  required double keyboard,
}) async {
  late FakeVoiceController controller;
  final fixture = await fixtureContainer(
    extraOverrides: [
      voiceControllerProvider.overrideWith((ref) {
        controller = FakeVoiceController(
          ref,
          session: FakeSession(),
          recording: true,
          clearsOnLeave: false,
          initial: VoiceState(
            channelId: 'c-main',
            state: VoiceSessionState.connected,
            connectedAt: DateTime.now().subtract(const Duration(seconds: 36)),
          ),
        );
        return controller;
      }),
    ],
  );
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter('/channels/c-general'),
        builder: appChromeBuilder,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  return (
    controller,
    () => teardownFixture(tester, fixture.container, fixture.db),
  );
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('keyboard up: a slim pill replaces the full strip', (
    tester,
  ) async {
    final (controller, done) = await _pump(tester, keyboard: 300);
    expect(find.byType(CallKeyboardPill), findsOneWidget);
    expect(find.byType(VoiceStripIndicator), findsNothing);
    expect(
      tester.getSize(find.byType(CallKeyboardPill)).height,
      lessThanOrEqualTo(AppSizes.rowTouch + 2 * AppSpacing.s4 + 2),
    );
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsOneWidget);
    final box = tester.getRect(find.byKey(const Key('composer-action-bar')));
    final pill = tester.getRect(
      find
          .descendant(
            of: find.byKey(CallKeyboardPill.pillKey),
            matching: find.byWidgetPredicate(
              (w) => w is DecoratedBox && w.decoration is BoxDecoration,
            ),
          )
          .first,
    );
    expect((pill.left, pill.right), (box.left, box.right));
    await tester.tap(find.byTooltip('Mute'));
    await tester.tap(find.byTooltip('Leave call'));
    expect(controller.calls, ['mute', 'leave']);
    await done();
  });

  testWidgets('keyboard down: the full strip, no pill', (tester) async {
    final (_, done) = await _pump(tester, keyboard: 0);
    expect(find.byType(CallKeyboardPill), findsNothing);
    expect(find.byType(VoiceStripIndicator), findsOneWidget);
    await done();
  });

  test('the pill needs a phone width, the keyboard, and a call elsewhere', () {
    bool shows({
      double width = 390,
      bool keyboardUp = true,
      VoiceSessionState state = VoiceSessionState.connected,
      String? call = 'c-main',
      bool otherCommunity = false,
    }) => showsCallKeyboardPill(
      width: width,
      keyboardUp: keyboardUp,
      state: state,
      callChannelId: call,
      channelId: 'c-general',
      callElsewhere: otherCommunity,
    );
    expect(shows(), isTrue);
    expect(shows(width: kCompactWidth), isFalse);
    expect(shows(keyboardUp: false), isFalse);
    expect(shows(state: VoiceSessionState.idle), isFalse);
    expect(shows(call: 'c-general'), isFalse);

    const idle = VoiceSessionState.idle;
    expect(shows(state: idle, call: null, otherCommunity: true), isTrue);
    expect(
      shows(state: idle, call: null, otherCommunity: true, keyboardUp: false),
      isFalse,
    );
    expect(
      shows(
        state: idle,
        call: null,
        otherCommunity: true,
        width: kCompactWidth,
      ),
      isFalse,
    );
    expect(
      shows(call: 'c-general', otherCommunity: true),
      isFalse,
      reason: 'a call here on screen already, whatever another community holds',
    );
  });
}
