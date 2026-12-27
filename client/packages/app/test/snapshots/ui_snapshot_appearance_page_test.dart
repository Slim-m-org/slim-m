// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Appearance at a laptop and two phones: plain, picture, own and Space
/// themes, the bar at its end, large text, a Not saved theme, one theme by day and one by night, text and
/// layout, and the page behind More display options.
library;

import 'package:flutter/painting.dart' show TextScaler;
import 'package:flutter/widgets.dart' show Key;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_bar.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _route = '/settings?pane=appearance';

Future<void> _render(
  WidgetTester tester,
  String viewport,
  String name,
  ThemeSelection selection, {
  String theme = 'dark',
  String route = _route,
  Finder? scrollTo,
  double textScale = 1,
  Future<void> Function(WidgetTester tester)? then,
}) => renderSurface(
  tester,
  route,
  viewport,
  theme,
  'settings-appearance-$name-$viewport-$theme',
  overrides: themesFixture(selection: selection),
  afterSettle: (tester) async {
    await then?.call(tester);
    await decodePictures(tester);
    if (scrollTo == null) return;
    await tester.ensureVisible(scrollTo);
    await tester.pump();
  },
  textScaler: textScale == 1 ? null : TextScaler.linear(textScale),
);

Future<void> _toEnd(WidgetTester tester) async {
  await tester.dragUntilVisible(
    find.byKey(ThemeBar.allKey),
    find.byKey(const Key('theme-bar-list')),
    const Offset(-300, 0),
  );
  await tester.drag(
    find.byKey(const Key('theme-bar-list')),
    const Offset(-300, 0),
  );
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUpAll(loadRealFonts);

  final byDay = officialSlot('heather');
  final byNight = officialSlot('low-orbit');
  for (final viewport in ['laptop-1440', 'phone-portrait', 'phone-320']) {
    testWidgets('a picture theme at $viewport', (tester) async {
      await _render(tester, viewport, 'top', wearing(byNight));
    });

    testWidgets('a light picture theme at $viewport', (tester) async {
      await _render(tester, viewport, 'top', wearing(byDay), theme: 'light');
    });

    testWidgets('a plain theme at $viewport', (tester) async {
      const forest = ThemeSlot(
        source: BuiltInThemeSource(AppThemeChoice.forest),
      );
      await _render(tester, viewport, 'plain', wearing(forest));
    });

    testWidgets('an own theme at $viewport', (tester) async {
      final own = mineSlot('harbour', harbour);
      await _render(tester, viewport, 'own', wearing(own));
    });

    testWidgets('the bar at its end at $viewport', (tester) async {
      await _render(tester, viewport, 'end', wearing(byNight), then: _toEnd);
    });

    testWidgets('text at 130 % at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'large-text',
        ThemeSelection(following: false, light: byDay, dark: byNight),
        textScale: 1.3,
      );
    });

    testWidgets('a Space theme at $viewport', (tester) async {
      await _render(tester, viewport, 'space', wearing(pineSlot));
    });

    testWidgets('a Not saved theme at $viewport', (tester) async {
      final lost = ThemeSlot(
        source: const SpaceThemeSource('gone'),
        document: lilac,
      );
      await _render(tester, viewport, 'unsaved', wearing(lost));
    });

    testWidgets('one theme by day, one by night at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'system',
        ThemeSelection(following: false, light: byDay, dark: byNight),
        theme: darkAndLight,
      );
    });

    testWidgets('text and layout at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'controls',
        byDevice,
        theme: darkAndLight,
        scrollTo: find.text('More display options'),
      );
    });

    testWidgets('more display options at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'display',
        byDevice,
        theme: darkAndLight,
        route: '$_route&page=display',
      );
    });
  }
}
