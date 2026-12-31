// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas button is pinned in the call dock by default: a fresh install, a list saved
/// before that default, a person who turned it off, and a dock too narrow to carry it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_button.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_call_controls_harness.dart';

const _voice = VoiceFlags(state: VoiceSessionState.connected, channelId: 'c1');

Finder _button(String tooltipStart) => find.byWidgetPredicate(
  (w) => w is CallDockButton && w.tooltip.startsWith(tooltipStart),
);

Future<ProviderContainer> _pump(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = await pumpVoiceCallDock(
    tester,
    _voice,
    canvasChannelId: 'c1',
    width: width < 600 ? width - 24 : width,
    touch: width < 600,
  );
  await tester.pump();
  await tester.pump();
  return container;
}

Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  testWidgets('a fresh install shows Open canvas in the dock', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester, 1280);
    expect(_button('Open canvas'), findsOneWidget);
    expect(_button('More'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets('a list saved before the default gets the canvas once', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.dock_pinned': ['soundboard'],
    });
    final container = await _pump(tester, 1280);
    expect(_button('Open canvas'), findsOneWidget);
    expect(container.read(voiceSettingsControllerProvider).dockPinned, [
      'soundboard',
      'canvas',
      'call-hand',
    ]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.voice.dock_pinned_canvas_default'), isTrue);

    await container
        .read(voiceSettingsControllerProvider.notifier)
        .setDockPinned('canvas', false);
    await _leave(tester);

    await _pump(tester, 1280);
    expect(
      _button('Open canvas'),
      findsNothing,
      reason: 'turned off, so it stays off after a restart',
    );
    await _leave(tester);
  });

  testWidgets('turning it off is remembered, not undone on the next start', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final container = await _pump(tester, 1280);
    await container
        .read(voiceSettingsControllerProvider.notifier)
        .setDockPinned('canvas', false);
    await tester.pump();
    expect(_button('Open canvas'), findsNothing);
    await _leave(tester);

    await _pump(tester, 1280);
    expect(_button('Open canvas'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getStringList('slimm.voice.dock_pinned'),
      isNot(contains('canvas')),
    );
    await _leave(tester);
  });

  testWidgets('a narrow dock keeps the canvas in More and loses nothing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pump(tester, 390);
    expect(tester.takeException(), isNull);
    expect(_button('Open canvas'), findsNothing);
    for (final stays in ['Share a screen', 'More', 'Leave call']) {
      expect(_button(stays), findsOneWidget, reason: stays);
    }
    await tester.tap(_button('More'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Open canvas'), findsWidgets);
    await _leave(tester);
  });
}
