// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Appearance at a laptop and a phone: a picture theme, a theme from the
/// Space, a Not saved theme, one theme by day and one by night, text and
/// layout, and the page behind More display options.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';

import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _route = '/settings?pane=appearance';

final _recent = [pineSlot, mineSlot('harbour', harbour)];

Future<void> _render(
  WidgetTester tester,
  String viewport,
  String name,
  ThemeSelection selection, {
  String theme = 'dark',
  String route = _route,
  Finder? scrollTo,
}) => renderSurface(
  tester,
  route,
  viewport,
  theme,
  'settings-appearance-$name-$viewport-$theme',
  overrides: themesFixture(selection: selection, recent: _recent),
  afterSettle: (tester) async {
    await decodePictures(tester);
    if (scrollTo == null) return;
    await tester.ensureVisible(scrollTo);
    await tester.pump();
  },
);

void main() {
  setUpAll(loadRealFonts);

  final byDay = officialSlot('heather');
  final byNight = officialSlot('low-orbit');
  for (final viewport in ['laptop-1280', 'phone-portrait']) {
    testWidgets('a picture theme at $viewport', (tester) async {
      await _render(tester, viewport, 'top', wearing(byNight));
    });

    testWidgets('a light picture theme at $viewport', (tester) async {
      await _render(tester, viewport, 'top', wearing(byDay), theme: 'light');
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
        scrollTo: find.byKey(AppearanceThemeCard.darkKey),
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
