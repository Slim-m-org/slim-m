// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer panel's edges in the real shell: a live call strip, a sheet
/// over the page, a composer that goes away, and a window resized across
/// the compact breakpoint.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/messages/providers/message_selection.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import '../voice/voice_controller_harness.dart';
import 'composer_panel_shell_harness.dart';

const _id = 'c-general';
const _emoji = ComposerPanelRequest(ComposerPanel.emoji);

Finder get _frame => find.byKey(const Key('composer-panel-frame'));
Finder get _bar => find.byKey(const Key('composer-action-bar'));
Finder get _field => find.byWidgetPredicate((w) => w is EditableText);

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == label,
);

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void _setKeyboard(WidgetTester tester, double height) {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  tester.view.padding = FakeViewPadding(
    top: 59,
    bottom: (homeIndicator - height).clamp(0, homeIndicator),
  );
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a live call strip does not move the composer or the panel', (
    tester,
  ) async {
    final fixture = await openPhoneChannel(
      tester,
      extraOverrides: [
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(
            ref,
            const VoiceState(
              channelId: 'c-main',
              state: VoiceSessionState.connected,
            ),
          ),
        ),
      ],
    );
    await tester.tap(_field);
    _setKeyboard(tester, 336);
    await _frames(tester);
    final resting = tester.getBottomLeft(_bar).dy;

    await tester.tap(_button('Insert emoji'));
    for (final height in [336.0, 150.0, 0.0]) {
      _setKeyboard(tester, height);
      await _frames(tester);
      expect(tester.getBottomLeft(_bar).dy, closeTo(resting, 0.5));
    }
    expect(tester.getBottomLeft(_frame).dy, closeTo(phoneSize.height, 0.5));
    await teardownFixture(tester, fixture.container, fixture.db);
  });

  testWidgets('back closes a sheet over the page, not the panel under it', (
    tester,
  ) async {
    final fixture = await openPhoneChannel(tester);
    fixture.container.read(composerPanelProvider(_id).notifier).state = _emoji;
    await _frames(tester);
    await tester.tap(_button('More actions'));
    await _frames(tester);
    expect(find.text('Photo library'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await _frames(tester);

    expect(find.text('Photo library'), findsNothing);
    expect(_frame, findsOneWidget);
    await teardownFixture(tester, fixture.container, fixture.db);
  });

  testWidgets('a composer that goes away takes its panel with it', (
    tester,
  ) async {
    final fixture = await openPhoneChannel(tester);
    final container = fixture.container;
    container.read(composerPanelProvider(_id).notifier).state = _emoji;
    await _frames(tester);
    expect(container.read(composerPanelOccupiedProvider(_id)), isTrue);

    container.read(messageSelectionProvider(_id).notifier).start('m1');
    await _frames(tester);

    expect(_frame, findsNothing);
    expect(container.read(composerPanelOccupiedProvider(_id)), isFalse);
    expect(container.read(composerPanelProvider(_id)), isNull);
    await teardownFixture(tester, fixture.container, fixture.db);
  });

  testWidgets('a panel left open does not reserve space at a wide width', (
    tester,
  ) async {
    final fixture = await openPhoneChannel(tester);
    tester.view.physicalSize = const Size(900, 700);
    await _frames(tester);
    final wide = tester.getBottomLeft(_bar).dy;

    tester.view.physicalSize = phoneSize;
    fixture.container.read(composerPanelProvider(_id).notifier).state = _emoji;
    await _frames(tester);
    tester.view.physicalSize = const Size(900, 700);
    await _frames(tester);

    expect(_frame, findsNothing);
    expect(tester.getBottomLeft(_bar).dy, closeTo(wide, 0.5));
    await teardownFixture(tester, fixture.container, fixture.db);
  });
}
