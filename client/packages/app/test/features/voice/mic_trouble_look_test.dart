// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An unmuted mic that stopped sending sound must not draw as a muted mic.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/mic_button.dart';
import 'package:slimm_app/src/features/channels/widgets/rail_footer_controls.dart';
import 'package:slimm_app/src/features/voice/providers/mic_status.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/mic_trouble_badge.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_call_controls_harness.dart';

Override _status(MicStatus status) =>
    micStatusProvider.overrideWith((ref) => Stream.value(status));

const _live = VoiceFlags(
  state: VoiceSessionState.connected,
  channelId: 'c1',
  microphoneEnabled: true,
);
const _muted = VoiceFlags(
  state: VoiceSessionState.connected,
  microphoneEnabled: false,
);

void main() {
  const tokens = AppTokens.light;

  testWidgets(
    'dock: a silent unmuted mic keeps the mic glyph and shows a badge',
    (tester) async {
      await pumpControls(
        tester,
        _live,
        extraOverrides: [_status(MicStatus.unavailable)],
      );
      await tester.pump();
      expect(find.byIcon(AppIcons.micOff), findsNothing);
      expect(find.byIcon(AppIcons.mic), findsOneWidget);
      expect(find.byKey(micTroubleBadgeKey), findsOneWidget);
      final chip = tester.widget<Container>(
        find
            .ancestor(
              of: find.byIcon(AppIcons.mic),
              matching: find.byWidgetPredicate(
                (w) => w is Container && w.decoration is BoxDecoration,
              ),
            )
            .first,
      );
      final border = chip.decoration! as BoxDecoration;
      expect((border.border! as Border).top.color, isNot(tokens.dangerBorder));
    },
  );

  testWidgets('dock: a deliberately muted mic stays slashed with no badge', (
    tester,
  ) async {
    await pumpControls(
      tester,
      _muted,
      extraOverrides: [_status(MicStatus.unavailable)],
    );
    await tester.pump();
    expect(find.byIcon(AppIcons.micOff), findsOneWidget);
    expect(find.byKey(micTroubleBadgeKey), findsNothing);
  });

  testWidgets('user panel: a silent unmuted mic is not the muted glyph', (
    tester,
  ) async {
    final container = await pumpControls(tester, _live);
    final controller = container.read(voiceControllerProvider.notifier);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, tokens),
        home: Scaffold(
          body: Row(
            children: railVoiceToggleButtons(
              voice: _live,
              voiceController: controller,
              mic: const MicButtonFacts(
                micOn: true,
                status: MicStatus.unavailable,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(AppIcons.micOff), findsNothing);
    expect(find.byIcon(AppIcons.mic), findsOneWidget);
    expect(find.byKey(micTroubleBadgeKey), findsOneWidget);
  });
}
