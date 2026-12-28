// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A pointer over the call's buttons, or a menu opened from them, never leaves
/// a node outside the reader's tree. On Windows such a node broke the tree, and
/// Narrator following the mouse then crashed the app; see docs/design/screen-reader-tree.md.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/platform_tree_faults.dart';
import 'voice_call_controls_harness.dart';

void main() {
  late SemanticsHandle handle;

  Future<void> pumpDock(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpVoiceCallDock(
      tester,
      const VoiceFlags(state: VoiceSessionState.connected),
      width: 900,
      session: InertSession(
        supportsAudioInputSelection: true,
        audioInputDeviceList: const [
          AudioDevice(id: 'usb-1', label: 'USB headset'),
          AudioDevice(id: 'usb-2', label: 'Webcam'),
        ],
      ),
    );
  }

  Future<void> expectWholeTree(WidgetTester tester, String when) async {
    for (var frame = 0; frame < 16; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        platformTreeFaults(tester),
        isEmpty,
        reason: '$when, frame $frame',
      );
    }
  }

  Offset at(WidgetTester tester, String label) =>
      tester.getCenter(find.bySemanticsLabel(RegExp('^$label')).first);

  testWidgets('hovering each button keeps the tree whole', (tester) async {
    await pumpDock(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final label in const [
      'Mute',
      'Deafen',
      'Turn on camera',
      'Share a screen',
      'Microphone options',
      'Screen share options',
      'Leave call',
    ]) {
      await mouse.moveTo(at(tester, label));
      await expectWholeTree(tester, 'over $label');
    }
    handle.dispose();
  });

  testWidgets('opening and closing a menu keeps the tree whole', (
    tester,
  ) async {
    await pumpDock(tester);
    for (final label in const ['Microphone options', 'Screen share options']) {
      await tester.tapAt(at(tester, label));
      await expectWholeTree(tester, '$label open');
      await tester.tapAt(const Offset(5, 5));
      await expectWholeTree(tester, '$label closed');
    }
    handle.dispose();
  });
}
