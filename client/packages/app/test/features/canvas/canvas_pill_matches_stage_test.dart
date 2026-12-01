// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decision 0148: the call pill on the canvas holds the same controls as the call stage's, apart from the canvas toggle.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/armed_stamp.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/live_call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_call_dock.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_button.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/canvas_call_dock_fixtures.dart';
import '../voice/voice_call_controls_harness.dart';

const _voice = VoiceFlags(state: VoiceSessionState.connected, channelId: 'c1');

final _overrides = [
  canvasStampsSupportedProvider.overrideWithValue(false),
  myChannelPermissionsProvider('c1').overrideWithValue(
    Perm.connect |
        Perm.speak |
        Perm.useSoundboard |
        Perm.viewChannel |
        Perm.viewTranscripts,
  ),
  liveCallTranscriptIdProvider('c1').overrideWithValue('t1'),
];

List<String> _inline(WidgetTester tester, Finder within) => [
  for (final e
      in find
          .descendant(of: within, matching: find.bySubtype<CallDockButton>())
          .evaluate())
    (e.widget as CallDockButton).tooltip,
]..sort();

Future<List<String>> _moreItems(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('More'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return [
    for (final e in find.bySubtype<AppMenuItem>().evaluate())
      (e.widget as AppMenuItem).label,
  ]..sort();
}

void main() {
  for (final pinned in [false, true]) {
    _matches(pinned: pinned);
  }
}

void _matches({required bool pinned}) {
  testWidgets('the canvas pill and the stage pill hold the same controls, '
      'More and its items included, but for the canvas toggle '
      '(soundboard ${pinned ? 'pinned' : 'in More'})', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final stage = await pumpVoiceCallDock(
      tester,
      _voice,
      canvasChannelId: 'c1',
      width: 1280,
      extraOverrides: _overrides,
    );
    if (pinned) {
      await stage
          .read(voiceSettingsControllerProvider.notifier)
          .setDockPinned('soundboard', true);
      await tester.pump();
    }
    final stageInline = _inline(tester, find.bySubtype<VoiceCallDock>());
    final stageMore = await _moreItems(tester);

    await tester.pumpWidget(const SizedBox());
    final canvas = await pumpCanvasCallDock(
      tester,
      withCall: true,
      callVoice: _voice,
      canvas: buildCanvasDockData(),
      width: 1280,
      overrides: _overrides,
    );
    if (pinned) {
      await canvas.container
          .read(voiceSettingsControllerProvider.notifier)
          .setDockPinned('soundboard', true);
      await tester.pump();
    }
    final canvasInline = _inline(tester, find.bySubtype<CanvasCallDock>());
    final canvasMore = await _moreItems(tester);

    expect(stageMore, isNotEmpty, reason: 'More has its items on the stage');
    expect(canvasMore, isNotEmpty, reason: 'and on the canvas');
    expect(canvasInline, stageInline);
    expect(canvasMore, [
      for (final item in stageMore)
        if (item != 'Open canvas' && item != 'Close canvas') item,
    ]);
    if (pinned) {
      expect(canvasInline, contains(startsWith('Soundboard')));
      expect(stageMore, isNot(contains('Soundboard')));
    }
    expect(stageMore, anyOf(contains('Open canvas'), contains('Close canvas')));
  });
}
