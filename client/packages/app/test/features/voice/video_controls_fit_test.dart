// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bar of an upright video is narrow: it drops parts in a fixed order,
/// keeps the size of what is left, and never overflows.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/downloads/download_state_icon.dart';
import 'package:slimm_app/src/features/voice/widgets/video_controls_bar.dart';
import 'package:slimm_design_system/design_system.dart';

const _bar = Key('bar');

Future<void> _pump(
  WidgetTester tester,
  double width, {
  required bool touch,
  bool low = false,
  double textScale = 1,
  Duration duration = const Duration(seconds: 42),
  double volume = 50,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: MediaQuery.withClampedTextScaling(
      minScaleFactor: textScale,
      maxScaleFactor: textScale,
      child: AppTouchTargets(
        enabled: touch,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              key: _bar,
              width: width,
              child: VideoControlsBar(
                playing: false,
                position: const Duration(seconds: 7),
                duration: duration,
                scrubMs: null,
                volume: volume,
                isFullscreen: false,
                save: kFileNotSaving,
                low: low,
                onPlayPause: () {},
                onScrub: (_) {},
                onToggleMute: () {},
                onVolume: (_) {},
                onVolumeEnd: (_) {},
                onToggleFullscreen: () {},
                onSave: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

/// What the bar carries, by name.
Set<String> _parts(WidgetTester tester) => {
  for (final label in ['Play', 'Full screen', 'Mute', 'Unmute', 'Save video'])
    if (_button(label).evaluate().isNotEmpty) label,
  for (final label in ['Seek', 'Volume'])
    if (_slider(label).evaluate().isNotEmpty) label,
  if (find.text('0:07').evaluate().isNotEmpty) 'played',
  if (find.textContaining('/').evaluate().isNotEmpty) 'whole time',
};

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == label,
);

Finder _slider(String label) =>
    find.byWidgetPredicate((w) => w is AppSlider && w.semanticLabel == label);

void main() {
  for (final touch in [true, false]) {
    final kind = touch ? 'touch' : 'a pointer';
    testWidgets('with $kind it fits every width and never shrinks a button', (
      tester,
    ) async {
      final button = touch ? 44.0 : 30.0;
      for (var width = 96.0; width <= 480; width += 6) {
        for (final scale in [1.0, 2.0]) {
          await _pump(tester, width, touch: touch, textScale: scale);
          expect(tester.takeException(), isNull, reason: '$width at $scale');
          final parts = _parts(tester);
          expect(parts, containsAll(['Play', 'Full screen', 'Seek']));
          for (final label in parts.intersection({
            'Play',
            'Full screen',
            'Mute',
            'Save video',
          })) {
            expect(tester.getSize(_button(label)).width, button);
          }
          expect(
            tester.getSize(find.byKey(_bar)).height,
            lessThanOrEqualTo(VideoControlsBar.height(touch)),
          );
        }
      }
    });
  }

  testWidgets(
    'with a pointer the volume slider goes before the time and save',
    (tester) async {
      await _pump(tester, 96, touch: false);
      expect(_parts(tester), {'Play', 'Full screen', 'Seek'});
      await _pump(tester, 186, touch: false);
      expect(_parts(tester), {'Play', 'Full screen', 'Mute', 'Volume', 'Seek'});
      await _pump(tester, 480, touch: false);
      expect(_parts(tester), {
        'Play',
        'Full screen',
        'Mute',
        'Volume',
        'Save video',
        'whole time',
        'Seek',
      });
    },
  );

  testWidgets('on touch there is no volume slider, and mute stays longest', (
    tester,
  ) async {
    await _pump(tester, 150, touch: true);
    expect(_parts(tester), {'Play', 'Full screen', 'Mute', 'Seek'});
    await _pump(tester, 480, touch: true);
    expect(_parts(tester), {
      'Play',
      'Full screen',
      'Mute',
      'Save video',
      'whole time',
      'Seek',
    });
  });

  testWidgets('a muted bar shows it at every width', (tester) async {
    for (final touch in [true, false]) {
      for (var width = 96.0; width <= 480; width += 6) {
        await _pump(tester, width, touch: touch, volume: 0);
        expect(tester.takeException(), isNull, reason: '$width');
        final parts = _parts(tester);
        expect(parts, containsAll(['Play', 'Unmute']), reason: '$width');
        // A pointer has no double tap, so it never gives up full screen.
        if (!touch || width >= 132) {
          expect(parts, contains('Full screen'), reason: '$width');
        }
      }
    }
  });

  testWidgets('a low bar is its buttons alone', (tester) async {
    for (final touch in [true, false]) {
      await _pump(tester, 300, touch: touch, low: true);
      expect(_parts(tester), isNot(contains('Seek')));
      expect(tester.getSize(find.byKey(_bar)).height, touch ? 52 : 40);
    }
  });
}
