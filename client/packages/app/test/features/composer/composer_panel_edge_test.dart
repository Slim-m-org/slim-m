// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's keyboard-space panels in the real phone shell: they reach
/// the screen's bottom edge with the last row under the home indicator, and
/// the composer holds still as the keyboard and a panel trade places.
///
/// The photo strip once passed its widget tests yet still stopped above the
/// home indicator on a phone, because the shell's own SafeArea had already
/// taken the inset; only the real shell shows that.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_panel_dock.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';
import 'composer_panel_shell_harness.dart';

const _id = 'c-general';
const _keyboard = 336.0;

Finder get _frame => find.byKey(const Key('composer-panel-frame'));
Finder get _bar => find.byKey(const Key('composer-action-bar'));
Finder get _field => find.descendant(
  of: _bar,
  matching: find.byWidgetPredicate((w) => w is EditableText),
);
Finder get _panelInput => find.descendant(
  of: _frame,
  matching: find.byWidgetPredicate((w) => w is AppInput),
);
Finder get _grid => find.byWidgetPredicate((w) => w is GridView);

Finder get _smile => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == 'Insert emoji',
);
Finder get _showKeyboard => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == 'Show keyboard',
);

void _setKeyboard(WidgetTester tester, double height) {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  tester.view.padding = FakeViewPadding(
    top: 59,
    bottom: (homeIndicator - height).clamp(0, homeIndicator),
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Pumps the phone shell, runs [body] with the panel [request] open (none when null), then tears the fixture down.
Future<void> _shell(
  WidgetTester tester,
  ComposerPanelRequest? request,
  Future<void> Function() body,
) async {
  final fixture = await openPhoneChannel(tester);
  if (request != null) {
    fixture.container.read(composerPanelProvider(_id).notifier).state = request;
    await _frames(tester);
  }
  await body();
  await teardownFixture(tester, fixture.container, fixture.db);
}

/// The keyboard up under a focused field, so its height is on record, then the field's own bar position.
Future<double> _withKeyboardUp(WidgetTester tester) async {
  await tester.tap(_field);
  _setKeyboard(tester, _keyboard);
  await _frames(tester);
  await tester.pump(composerKeyboardSettle);
  return tester.getBottomLeft(_bar).dy;
}

void main() {
  setUpAll(loadRealFonts);

  for (final (name, request) in [
    ('photo strip', const ComposerPanelRequest(ComposerPanel.photos)),
    ('emoji picker', const ComposerPanelRequest(ComposerPanel.emoji)),
    ('GIF picker', const ComposerPanelRequest(ComposerPanel.gif)),
  ]) {
    testWidgets('the $name runs to the screen edge in the real shell', (
      tester,
    ) async {
      await _shell(tester, request, () async {
        expect(_frame, findsOneWidget);
        expect(
          tester.getBottomLeft(_frame).dy,
          closeTo(phoneSize.height, 0.5),
          reason: 'the panel must reach the bottom edge, under the indicator',
        );
      });
    });
  }

  for (final (name, request) in [
    ('photo strip', const ComposerPanelRequest(ComposerPanel.photos)),
    ('emoji picker', const ComposerPanelRequest(ComposerPanel.emoji)),
    ('GIF picker', const ComposerPanelRequest(ComposerPanel.gif)),
  ]) {
    testWidgets('the $name is flush to both screen sides with no sheet look', (
      tester,
    ) async {
      await _shell(tester, request, () async {
        final frame = tester.getRect(_frame);
        expect(frame.left, 0);
        expect(frame.right, phoneSize.width);
        final firstContent = tester.getTopLeft(
          find
              .descendant(
                of: _frame,
                matching: find.byWidgetPredicate(
                  (w) => w is AppInput || w is Text || w is GridView,
                ),
              )
              .first,
        );
        expect(
          firstContent.dy - frame.top,
          lessThanOrEqualTo(AppSpacing.s12),
          reason: 'content starts under the hairline, not under a handle row',
        );
      });
    });
  }

  testWidgets('the photo grid starts right under its one-line header', (
    tester,
  ) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.photos),
      () async {
        final gap = tester.getTopLeft(_grid).dy - tester.getTopLeft(_frame).dy;
        expect(
          gap,
          lessThanOrEqualTo(AppSizes.controlLg + 2 * AppSpacing.s4),
          reason: 'no lower than the GIF grid under its search row',
        );
        expect(
          gap,
          lessThanOrEqualTo(AppSizes.controlMd + 1.5),
          reason: "header plus the hairline",
        );
      },
    );
  });

  testWidgets('the photo grid scrolls its last row clear of the indicator', (
    tester,
  ) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.photos),
      () async {
        expect(tester.getBottomLeft(_grid).dy, closeTo(phoneSize.height, 0.5));
        await tester.drag(_grid, const Offset(0, -20000));
        await tester.pump();
        final last = tester.getBottomLeft(find.byKey(const ValueKey('p59'))).dy;
        expect(
          last,
          closeTo(phoneSize.height - homeIndicator - AppSpacing.s4, 2),
          reason: 'rows scroll under the indicator and rest above it',
        );
      },
    );
  });

  testWidgets('the keyboard handing over to a panel does not move the bar', (
    tester,
  ) async {
    await _shell(tester, null, () async {
      final resting = await _withKeyboardUp(tester);

      await tester.tap(_smile);
      for (final height in [_keyboard, 220.0, 90.0, 0.0]) {
        _setKeyboard(tester, height);
        await _frames(tester);
        expect(tester.getBottomLeft(_bar).dy, closeTo(resting, 0.5));
      }
      expect(_frame, findsOneWidget);
      expect(tester.getBottomLeft(_frame).dy, closeTo(phoneSize.height, 0.5));
    });
  });

  testWidgets('tapping the field swaps the panel for the keyboard in place', (
    tester,
  ) async {
    await _shell(tester, null, () async {
      final resting = await _withKeyboardUp(tester);
      await tester.tap(_smile);
      _setKeyboard(tester, 0);
      await _frames(tester);
      expect(_frame, findsOneWidget);

      await tester.tap(_field);
      await _frames(tester);
      expect(_frame, findsOneWidget, reason: 'held until the keyboard comes');
      for (final height in [90.0, 220.0, _keyboard]) {
        _setKeyboard(tester, height);
        await _frames(tester);
        expect(tester.getBottomLeft(_bar).dy, closeTo(resting, 0.5));
      }
      expect(_frame, findsNothing);
      expect(tester.getBottomLeft(_bar).dy, closeTo(resting, 0.5));
    });
  });

  testWidgets('with no keyboard coming the panel gives its space back', (
    tester,
  ) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.emoji),
      () async {
        await tester.tap(_field);
        await _frames(tester);
        expect(_frame, findsOneWidget);
        await tester.pump(composerPanelKeyboardWait);

        expect(_frame, findsNothing);
      },
    );
  });

  testWidgets('the smile button becomes a keyboard button while open', (
    tester,
  ) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.emoji),
      () async {
        expect(_showKeyboard, findsOneWidget);
        expect(_smile, findsNothing);
        await tester.tap(_showKeyboard);
        await _frames(tester);
        await tester.pump(composerPanelKeyboardWait);

        expect(_frame, findsNothing);
        expect(_smile, findsOneWidget);
      },
    );
  });

  testWidgets('only one panel is open at a time', (tester) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.photos),
      () async {
        expect(find.byKey(const ValueKey('p0')), findsOneWidget);

        await tester.tap(_smile);
        await _frames(tester);

        expect(_frame, findsOneWidget);
        expect(find.byKey(const ValueKey('p0')), findsNothing);
        expect(
          find.bySemanticsLabel('Close emoji and GIF picker'),
          findsOneWidget,
        );
      },
    );
  });

  testWidgets('back closes the panel before it leaves the channel', (
    tester,
  ) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.emoji),
      () async {
        await tester.binding.handlePopRoute();
        await _frames(tester);

        expect(_frame, findsNothing);
        expect(_bar, findsOneWidget, reason: 'still on the channel');
      },
    );
  });

  testWidgets('swiping the top row down closes the panel', (tester) async {
    await _shell(
      tester,
      const ComposerPanelRequest(ComposerPanel.emoji),
      () async {
        await tester.fling(_panelInput, const Offset(0, 300), 1500);
        await tester.pump(const Duration(milliseconds: 400));

        expect(_frame, findsNothing);
      },
    );
  });
}
