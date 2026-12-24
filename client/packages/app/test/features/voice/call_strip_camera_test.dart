// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The collapsed call strip says what is being sent, to a screen reader too,
/// and can stop the camera without going back to the call.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import 'voice_controller_harness.dart';

const _onCamera = VoiceState(
  channelId: 'c-main',
  state: VoiceSessionState.connected,
  cameraEnabled: true,
);

Future<void> _withStrip(
  WidgetTester tester, {
  required double width,
  required double textScale,
  required Future<void> Function(FakeSession session) body,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final session = FakeSession();
  final fixture = await fixtureContainer(
    extraOverrides: [
      voiceControllerProvider.overrideWith(
        (ref) => FixedVoiceController(ref, _onCamera, session),
      ),
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-general'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await body(session);
  });
}

bool _cut(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(find.text(text)).didExceedMaxLines;

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a screen reader hears the camera and can stop it', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _withStrip(
      tester,
      width: 390,
      textScale: 1,
      body: (session) async {
        expect(
          find.bySemanticsLabel('Return to call, main. Camera on'),
          findsOneWidget,
        );
        await tester.tap(find.bySemanticsLabel('Turn camera off'));
        await tester.pump();
        expect(session.cameraToggles, [false]);
      },
    );
    semantics.dispose();
  });

  for (final (width, scale) in const [
    (320.0, 1.0),
    (320.0, 2.0),
    (390.0, 1.3),
  ]) {
    testWidgets('the words stay whole at $width wide, text x$scale', (
      tester,
    ) async {
      await _withStrip(
        tester,
        width: width,
        textScale: scale,
        body: (_) async {
          expect(_cut(tester, 'Camera on'), isFalse);
          final strip = tester.getRect(find.byKey(voiceStripKey));
          for (final label in ['Mute', 'Turn camera off', 'Leave call']) {
            final button = tester.getRect(
              find.byWidgetPredicate(
                (w) => w is AppIconButton && w.semanticLabel == label,
              ),
            );
            expect(strip.expandToInclude(button), strip, reason: label);
          }
          expect(tester.takeException(), isNull);
        },
      );
    });
  }
}
