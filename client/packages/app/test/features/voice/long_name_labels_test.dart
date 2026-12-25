// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A very long name on a share is cut so "'s screen" stays, and the caption stays out of the pen bar's way.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/widgets/call_people_strip.dart';
import 'package:slimm_app/src/features/messages/widgets/media_label.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/widgets/name_label.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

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
  bool touch = false,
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
        home: Scaffold(
          body: AppTouchTargets(enabled: touch, child: child),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

/// The widest strip the app gives a watcher: the codec mark and the chip with a real reading.
final _quality = Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    const SizedBox(width: 28, height: 28),
    AppButton(
      label: '360p 28',
      icon: AppIcons.requestLatency,
      size: AppButtonSize.sm,
      variant: AppButtonVariant.ghost,
      onPressed: () {},
    ),
  ],
);

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a long full screen title takes the room two pictures leave', (
    tester,
  ) async {
    final people = [
      const VoiceParticipant(
        identity: 'me',
        name: 'Me',
        isSpeaking: false,
        isMuted: false,
        isLocal: true,
        isScreenSharing: false,
      ),
      VoiceParticipant(
        identity: 'u-long',
        name: _name,
        isSpeaking: false,
        isMuted: false,
        isLocal: false,
        isScreenSharing: true,
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [voiceSilentRosterProvider.overrideWithValue(people)],
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 330,
                child: FullscreenHeaderTitle(
                  title: SizedBox(key: Key('title'), width: 900, height: 20),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // Two pictures and the gaps beside and between them.
    expect(tester.getSize(find.byKey(const Key('title'))).width, 330 - 68);
  });

  for (final (name, screen, tile) in [
    // The tile sizes the app really gives a share on these screens.
    ('390x844', const Size(390, 844), const Size(358, 201)),
    ('844x390', const Size(844, 390), const Size(231, 130)),
    ('1280x800', const Size(1280, 800), const Size(900, 560)),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final sharer in ['Ada', _name]) {
        testWidgets('the pen bar keeps the lower edge: $name, text $scale, '
            '${sharer.length} letters', (tester) async {
          await _pump(
            tester,
            Center(
              child: SizedBox.fromSize(
                size: tile,
                child: ScreenShareStage(
                  sharerName: sharer,
                  annotateSharerId: 'u-long',
                  stripQuality: (_) => _quality,
                  onExpand: () {},
                  child: const ColoredBox(color: Color(0xFF20252B)),
                ),
              ),
            ),
            size: screen,
            scale: scale,
          );
          final stage = tester.getRect(find.bySubtype<ScreenShareStage>());
          final pen = find.bySemanticsLabel("Draw on $sharer's screen");
          final chip = find.bySubtype<MediaLabelChip>();
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);

          for (final at in [Offset.zero, stage.center]) {
            await mouse.moveTo(at);
            await tester.pump(const Duration(milliseconds: 400));
            final bar = tester.getRect(pen);
            expect(bar.top, greaterThan(stage.center.dy));
            expect(stage.bottom - bar.bottom, lessThan(16));
            final caption = tester.getRect(chip);
            expect(caption.overlaps(bar), isFalse);
            expect(caption.right, lessThanOrEqualTo(stage.right));
            final full = find.byTooltip('Full screen');
            expect(full, at == Offset.zero ? findsNothing : findsOneWidget);
            if (at != Offset.zero) {
              for (final button in ['Full screen', 'Stream options']) {
                final rect = tester.getRect(find.byTooltip(button));
                expect(rect.left, greaterThanOrEqualTo(stage.left + 8));
                expect(rect.right, lessThanOrEqualTo(stage.right - 8));
              }
              expect(caption.overlaps(tester.getRect(full)), isFalse);
              expect(
                caption.overlaps(
                  tester.getRect(find.byTooltip('Stream options')),
                ),
                isFalse,
              );
            }
          }
          expect(tester.takeException(), isNull);
          await tester.pump(const Duration(seconds: 6));
        });
      }
    }
  }

  testWidgets('a turned phone fits its bigger buttons on a small tile', (
    tester,
  ) async {
    await _pump(
      tester,
      Center(
        child: SizedBox(
          width: 231,
          height: 130,
          child: ScreenShareStage(
            sharerName: 'Ada',
            stripQuality: (_) => _quality,
            onExpand: () {},
            child: const ColoredBox(color: Color(0xFF20252B)),
          ),
        ),
      ),
      size: const Size(844, 390),
      scale: 1,
      touch: true,
    );
    await tester.tapAt(const Offset(422, 195));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byTooltip('Full screen'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 6));
  });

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
