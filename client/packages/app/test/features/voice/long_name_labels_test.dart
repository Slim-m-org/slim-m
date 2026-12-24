// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A very long name on a share is cut so "'s screen" stays, and its caption never runs under the pen bar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/media_label.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/widgets/name_label.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_sync.dart';
import '../../ui_snapshot_fonts.dart' show loadRealFonts;

final _name = 'MIKELLEKLELKEKLEL' * 3 + 'KEKLEKLEK';

ScreenAnnotationFeed _feed() =>
    ScreenAnnotationFeed(
      selfId: () => 'me',
      callChannelId: () => 'call',
      callMembers: () => const ['me', 'u-long'],
    )..handle(
      const api.CanvasScreenAnnotation(
        channelId: 'call',
        userId: 'u-long',
        targetUserId: 'u-long',
        kind: 'consent',
        points: [],
        ended: false,
        allowed: true,
        aspect: 16 / 9,
      ),
    );

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required Size size,
  required double scale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        screenAnnotationFeedProvider.overrideWithValue(_feed()),
        voiceFlagsProvider.overrideWithValue(
          const VoiceFlags(channelId: 'call'),
        ),
        syncControllerProvider.overrideWith(NoopSyncController.new),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUpAll(loadRealFonts);

  for (final (width, scale) in [(390.0, 1.0), (390.0, 2.0), (1280.0, 2.0)]) {
    testWidgets('the caption clears the pen bar at $width, text $scale', (
      tester,
    ) async {
      await _pump(
        tester,
        ScreenShareStage(
          sharerName: _name,
          annotateSharerId: 'u-long',
          child: const ColoredBox(color: Color(0xFF20252B)),
        ),
        size: Size(width, 700),
        scale: scale,
      );
      final chip = tester.getRect(find.bySubtype<MediaLabelChip>());
      final pen = tester.getRect(
        find.bySemanticsLabel("Draw on $_name's screen"),
      );
      expect(chip.overlaps(pen), isFalse);
      expect(pen.bottom, lessThanOrEqualTo(chip.top));
      expect(chip.right, lessThanOrEqualTo(width));
      expect(tester.takeException(), isNull);
    });
  }

  for (final suffix in ["'s screen", "'s camera", "'s stream"]) {
    testWidgets('a long name gives way and "$suffix" stays', (tester) async {
      await _pump(
        tester,
        Center(child: SizedBox(width: 200, child: NameLabel('$_name$suffix'))),
        size: const Size(390, 700),
        scale: 2,
      );
      final kept = tester.getRect(find.text(suffix));
      expect(kept.right, lessThanOrEqualTo(295));
      expect(
        tester.getSize(find.text(suffix)).width,
        greaterThan(60),
        reason: 'the words are whole',
      );
      expect(find.bySemanticsLabel('$_name$suffix'), findsOneWidget);
      expect(find.byTooltip('$_name$suffix'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('with no room for the words the label is cut as one', (
    tester,
  ) async {
    await _pump(
      tester,
      Center(child: SizedBox(width: 60, child: NameLabel("$_name's screen"))),
      size: const Size(390, 700),
      scale: 3,
    );
    expect(tester.takeException(), isNull);
    expect(find.text("$_name's screen"), findsOneWidget);
  });

  testWidgets('a label that fits stays one text', (tester) async {
    await _pump(
      tester,
      const Center(child: NameLabel("Ada's screen")),
      size: const Size(390, 700),
      scale: 1,
    );
    expect(find.text("Ada's screen"), findsOneWidget);
    expect(find.byTooltip("Ada's screen"), findsNothing);
  });
}
