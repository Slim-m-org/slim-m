// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What Appearance says while System is chosen, measured in the app's own
/// font: two short lines at most, that never move the bar under the finger.
library;

import 'package:flutter/rendering.dart' show RenderParagraph, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_bar.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart' show loadRealFonts;
import 'theme_bar_rig.dart';
import 'themes_rig.dart';

final _captionLine = AppText.caption.fontSize! * AppText.caption.height!;

void main() {
  setUpAll(loadRealFonts);

  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('at ${width.toInt()} wide', (tester) async {
      final rig = ThemesRig();
      for (final choice in [AppThemeChoice.light, AppThemeChoice.catppuccin]) {
        await rig.wear(ThemeSlot(source: BuiltInThemeSource(choice)));
      }
      await rig.open(tester, size: Size(width, 780));
      double between() =>
          tester.getTopLeft(themeBar).dy -
          tester.getBottomLeft(find.byKey(AppearanceThemeCard.stageKey)).dy;
      final before = between();
      await chooseTile(tester, ThemeBar.systemKey);
      final line = tester.renderObject<RenderParagraph>(
        find.text('Your last light and dark theme: Light, Catppuccin'),
      );
      expect(line.didExceedMaxLines, isFalse);
      expect(line.size.height, lessThanOrEqualTo(2 * _captionLine + 1));
      expect(between(), moreOrLessEquals(before, epsilon: 0.5));
    });
  }
}
