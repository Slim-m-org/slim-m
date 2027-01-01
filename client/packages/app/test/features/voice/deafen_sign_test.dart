// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deafened reads as crossed headphones wherever the control stands.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import 'voice_controller_harness.dart';

void main() {
  testWidgets('the call strip shows the sign the channel list shows', (
    tester,
  ) async {
    final fixture = await fixtureContainer(
      extraOverrides: [
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(
            ref,
            const VoiceState(
              channelId: 'c-main',
              state: VoiceSessionState.connected,
              deafened: true,
            ),
          ),
        ),
      ],
    );
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-general'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byIcon(AppIcons.headphonesOff), findsOneWidget);
    expect(find.byIcon(AppIcons.speakerOff), findsNothing);
    await teardownFixture(tester, fixture.container, fixture.db);
  });
}
