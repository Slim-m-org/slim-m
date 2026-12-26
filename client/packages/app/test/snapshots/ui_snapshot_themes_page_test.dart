// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Appearance > Themes at a laptop and a phone: the groups, one
/// slot's page, a Not saved theme, empty and failed sections, a tile's menu
/// and sheet, the confirms, trying a theme, and a file that would not open.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';

import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _route = '/settings?pane=appearance&page=themes';
const _viewports = ['laptop-1280', 'phone-portrait'];

Finder _key(String key) => find.byKey(Key(key));

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find
        .descendant(
          of: _key('themes-page-list'),
          matching: find.byWidgetPredicate((w) => w is Scrollable),
        )
        .first,
  );
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await decodePictures(tester);
}

Future<void> _tapIn(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _render(
  WidgetTester tester,
  String viewport,
  String theme,
  String name, {
  List<Override>? overrides,
  Future<void> Function(WidgetTester tester)? then,
}) => renderSurface(
  tester,
  _route,
  viewport,
  theme,
  '$name-$viewport-$theme',
  overrides: overrides ?? themesFixture(),
  afterSettle: (tester) async {
    await decodePictures(tester);
    await then?.call(tester);
  },
);

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in _viewports) {
    testWidgets('the gallery at $viewport', (tester) async {
      await _render(tester, viewport, darkAndLight, 'settings-themes-gallery');
    });

    testWidgets('yours and the Space at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        darkAndLight,
        'settings-themes-space',
        then: (tester) => _reveal(tester, _key('theme-space:pumpkin')),
      );
    });

    testWidgets('a Not saved theme at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'dark',
        'settings-themes-unsaved',
        overrides: themesFixture(
          selection: wearing(
            ThemeSlot(source: const SpaceThemeSource('gone'), document: lilac),
          ),
        ),
        then: (tester) => _reveal(tester, _key('theme-keep-space:gone')),
      );
    });

    testWidgets('empty sections at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        darkAndLight,
        'settings-themes-empty',
        overrides: themesFixture(mine: false, emptyStore: true),
        then: (tester) => _reveal(tester, _key('theme-space-empty')),
      );
    });

    testWidgets('a store that failed at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        darkAndLight,
        'settings-themes-error',
        overrides: themesFixture(store: false),
        then: (tester) => _reveal(tester, _key('themes-space-error')),
      );
    });

    testWidgets('trying a theme at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        darkAndLight,
        'settings-themes-try',
        then: (tester) => _tapIn(tester, _key('theme-try')),
      );
    });
  }

  testWidgets('right-click on an own theme', (tester) async {
    await _render(
      tester,
      'laptop-1280',
      darkAndLight,
      'settings-themes-menu-mine',
      then: (tester) async {
        await _reveal(tester, _key('theme-mine:harbour'));
        await tester.tapAt(
          tester.getCenter(_key('theme-mine:harbour')),
          buttons: kSecondaryButton,
        );
        await _settle(tester);
      },
    );
  });

  testWidgets('the menu button on the Space default, for an admin', (
    tester,
  ) async {
    await _render(
      tester,
      'laptop-1280',
      'dark',
      'settings-themes-menu-space-admin',
      then: (tester) async {
        await _reveal(tester, _key('theme-menu-space:pine'));
        await _tapIn(tester, _key('theme-menu-space:pine'));
      },
    );
  });

  testWidgets('a long-press on the Space default on a phone', (tester) async {
    await _render(
      tester,
      'phone-portrait',
      darkAndLight,
      'settings-themes-sheet-space',
      then: (tester) async {
        await _reveal(tester, _key('theme-space:pine'));
        await tester.longPress(_key('theme-space:pine'));
        await _settle(tester);
      },
    );
  });

  for (final viewport in _viewports) {
    testWidgets('confirming a removal at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'dark',
        'settings-themes-confirm-remove',
        then: (tester) async {
          await _reveal(tester, _key('theme-menu-space:pine'));
          await _tapIn(tester, _key('theme-menu-space:pine'));
          await _tapIn(tester, find.text('Remove'));
        },
      );
    });

    testWidgets('confirming a delete at $viewport', (tester) async {
      await _render(
        tester,
        viewport,
        'light',
        'settings-themes-confirm-delete',
        then: (tester) async {
          await _reveal(tester, _key('theme-menu-mine:harbour'));
          await _tapIn(tester, _key('theme-menu-mine:harbour'));
          await _tapIn(tester, find.text('Delete'));
        },
      );
    });
  }

  testWidgets('a file that would not open', (tester) async {
    await _render(
      tester,
      'laptop-1280',
      'dark',
      'settings-themes-file-error',
      overrides: themesFixture(pick: badFile),
      then: (tester) async {
        await _reveal(tester, _key('theme-open-file'));
        await _tapIn(tester, _key('theme-open-file'));
        await tester.pump(const Duration(milliseconds: 350));
      },
    );
  });
}
