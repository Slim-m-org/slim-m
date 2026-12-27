// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Themes page's grid: how many across, that nothing overflows down to
/// 360 px and 130 %, that a menu button stays clear of the name, and that a
/// long list builds only what is near.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_preview.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

const _long = 'A theme with quite a long name indeed 40';

void main() {
  for (final (size, columns) in [
    (const Size(1440, 900), 3),
    (const Size(768, 1024), 3),
    (const Size(390, 844), 2),
    (const Size(360, 740), 2),
  ]) {
    testWidgets('${size.width.toInt()} wide shows $columns across, 16 apart', (
      tester,
    ) async {
      await ThemesRig().open(tester, page: 'themes', size: size);
      final tiles = [
        for (final id in ['light', 'dark', 'softDark', 'trueBlack'])
          tester.getRect(themeTile('builtin:$id')),
      ];
      expect(tiles.where((r) => r.top == tiles.first.top), hasLength(columns));
      expect(tiles[1].left - tiles[0].right, closeTo(16, 0.5));
      final preview = tester.getSize(
        find
            .descendant(
              of: themeTile('builtin:dark'),
              matching: find.byWidgetPredicate(
                (w) => w is ThemePreview && w.slot.name == 'Dark',
              ),
            )
            .first,
      );
      expect(preview.width / preview.height, closeTo(1.6, 0.02));
    });
  }

  for (final (width, scale) in [(360.0, 1.0), (360.0, 1.3), (1280.0, 1.3)]) {
    testWidgets('every state fits at ${width.toInt()} wide and '
        '${(scale * 100).round()} %', (tester) async {
      final rig = ThemesRig(
        space: FakeThemeSpace(
          defaultId: 't1',
          themes: [
            shared('t1', themeDoc(_long)),
            sharedFile('t2', 'Faint', failingDocument().toJson()),
            sharedFile('t3', 'Later', {'format': 'newer'}),
          ],
        ),
      );
      final own = await rig.container
          .read(myThemesProvider.notifier)
          .save(themeDoc(_long));
      await rig.wear(
        ThemeSlot(source: const FileThemeSource(), document: themeDoc(_long)),
      );
      await rig.open(
        tester,
        page: 'themes',
        size: Size(width, 740),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      for (final id in ['file', 'mine:$own', 'space:t1', 'space:t3']) {
        await reveal(tester, themeTile(id));
        final rect = tester.getRect(themeTile(id));
        expect(rect.left, greaterThanOrEqualTo(0), reason: id);
        expect(rect.right, lessThanOrEqualTo(width), reason: id);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the menu button is always there on own themes, beside the name '
      'and not under it', (tester) async {
    final rig = ThemesRig();
    final own = await rig.container
        .read(myThemesProvider.notifier)
        .save(themeDoc(_long));
    await rig.open(tester, page: 'themes');
    await reveal(tester, themeTile('mine:$own'));
    final button = byKey('theme-menu-mine:$own');
    expect(button.hitTestable(), findsOneWidget);
    final name = tester.getRect(
      find.descendant(of: themeTile('mine:$own'), matching: find.text(_long)),
    );
    expect(name.right, lessThanOrEqualTo(tester.getRect(button).left));
  });

  testWidgets('fifty Space themes on a phone build only what is near', (
    tester,
  ) async {
    final rig = ThemesRig(
      space: FakeThemeSpace(
        themes: [
          for (var i = 0; i < 50; i++) shared('t$i', themeDoc('Theme $i')),
        ],
      ),
    );
    await rig.open(tester, page: 'themes', size: phone);
    await reveal(tester, themeTile('space:t0'));
    final built = find
        .byWidgetPredicate((w) => '${w.key}'.contains('theme-space:'))
        .evaluate()
        .length;
    expect(built, inInclusiveRange(1, 24));
  });

  testWidgets('a ring round a tile at the edge is not cut off', (tester) async {
    final rig = ThemesRig();
    await rig.wear(const ThemeSlot.plainLight());
    await rig.open(tester, page: 'themes', size: phone);
    final tile = tester.getRect(themeTile('builtin:light'));
    final clip = find.ancestor(
      of: byKey('themes-page-list'),
      matching: find.byWidgetPredicate(
        (w) => w is ClipRect && w.clipper != null,
      ),
    );
    final widget = tester.widget<ClipRect>(clip.first);
    final box = tester.getRect(clip.first);
    final cut = widget.clipper!.getClip(box.size).shift(box.topLeft);
    expect(cut.left, lessThanOrEqualTo(tile.left - 3));
  });
}
