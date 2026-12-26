// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The editor's picture settings: how much shows in the chat and beside it,
/// the fade towards new messages, the fold, and a preview that shows them all.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_draft.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_slider_row.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_picture_card.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_stage.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

final _pictured = ThemeEditorSeed(
  ShippedThemes.dusk.copyWith(name: 'Dusk copy'),
  picture: const OfficialPicture('dusk'),
);

Future<ThemesRig> _open(
  WidgetTester tester, {
  ThemeEditorSeed? seed,
  Size size = laptop,
}) async {
  final rig = ThemesRig();
  await rig.open(tester, page: 'editor', seed: seed, size: size);
  await decode(tester);
  return rig;
}

ThemePicture _shown(WidgetTester tester) =>
    tester.widget<ThemeStage>(byKey('theme-editor-preview')).treatment!;

Finder _slider(Key key) => find.descendant(
  of: find.byKey(key),
  matching: find.byWidgetPredicate((w) => w is Slider && w.divisions != null),
);

/// Taps the slider at [share] of its track.
Future<void> _set(WidgetTester tester, Key key, double share) async {
  await tester.ensureVisible(find.byKey(key));
  await settle(tester);
  final track = tester.getRect(_slider(key));
  final x = (track.width * share).clamp(2.0, track.width - 2);
  await tester.tapAt(Offset(track.left + x, track.center.dy));
  await settle(tester);
}

const _all = [
  ThemePictureCard.chatSliderKey,
  ThemePictureCard.panelSliderKey,
  ThemePictureCard.fadeSliderKey,
];

void main() {
  testWidgets('without a picture there is only the row that adds one', (
    tester,
  ) async {
    await _open(tester);
    expect(find.text('Add a picture'), findsOneWidget);
    for (final key in [..._all, ThemePictureCard.moreKey]) {
      expect(find.byKey(key), findsNothing);
    }
    expect(find.text('How much of it shows.'), findsNothing);
  });

  testWidgets('higher shows more of the picture, and both ends stay named', (
    tester,
  ) async {
    await _open(tester, seed: _pictured);
    expect(find.text('How much of it shows.'), findsOneWidget);
    for (final key in [
      ThemePictureCard.chatSliderKey,
      ThemePictureCard.panelSliderKey,
    ]) {
      double veil() => key == ThemePictureCard.chatSliderKey
          ? _shown(tester).dim
          : _shown(tester).panelDim!;
      await _set(tester, key, 0);
      final least = veil();
      await _set(tester, key, 1);
      expect(veil(), lessThan(least));
      final row = find.ancestor(
        of: find.byKey(key),
        matching: find.byWidgetPredicate(
          (w) => w is SettingsSliderRow && w.sliderKey == key,
        ),
      );
      final most = tester.widget<SettingsSliderRow>(row).maxLabel;
      expect(
        find.descendant(of: row, matching: find.text(most)),
        findsNWidgets(2),
        reason: 'the value and the end beside it',
      );
    }
  });

  testWidgets(
    'the order is chat, side panels, fade, and the rest behind More',
    (tester) async {
      await _open(tester, seed: _pictured);
      final tops = [
        ThemePictureCard.rowKey,
        ..._all,
        ThemePictureCard.moreKey,
      ].map((k) => tester.getRect(find.byKey(k)).top).toList();
      expect(tops, [...tops]..sort());
      expect(find.byKey(ThemePictureCard.blurSliderKey), findsNothing);
      await tapIn(tester, find.byKey(ThemePictureCard.moreKey));
      expect(find.byKey(ThemePictureCard.blurSliderKey), findsOneWidget);
      expect(find.text('Vignette'), findsOneWidget);
    },
  );

  testWidgets('side panels follow the chat until they are set, each shows in '
      'the preview at once, and Save keeps them', (tester) async {
    final rig = await _open(tester, seed: _pictured);
    await _set(tester, ThemePictureCard.chatSliderKey, 0);
    expect(_shown(tester).dim, closeTo(kBackgroundMaxDim, 0.001));
    expect(_shown(tester).panelDim, isNull);
    expect(
      tester.widget<Slider>(_slider(ThemePictureCard.panelSliderKey)).value,
      closeTo(0.05, 0.001),
    );

    await _set(tester, ThemePictureCard.panelSliderKey, 1);
    await _set(tester, ThemePictureCard.fadeSliderKey, 0.5);
    final shown = _shown(tester);
    expect(shown.dim, closeTo(kBackgroundMaxDim, 0.001));
    expect(shown.panelDim, lessThan(shown.dim));
    expect(shown.fade, closeTo(0.5, 0.001));

    await tapIn(tester, byKey('theme-editor-save'));
    final kept = rig.container.read(myThemesProvider).single.document.picture!;
    expect((kept.panelDim, kept.fade), (shown.panelDim, shown.fade));
  });

  testWidgets('the strongest setting still leaves text readable', (
    tester,
  ) async {
    await _open(tester, seed: _pictured);
    await _set(tester, ThemePictureCard.chatSliderKey, 1);
    final range = tester
        .widget<ThemeStage>(byKey('theme-editor-preview'))
        .picture!
        .range;
    expect(
      _shown(tester).dim,
      greaterThanOrEqualTo(minimumBackgroundDim(AppTokens.mocha, range)),
    );
  });

  for (final (name, size) in [('laptop', laptop), ('phone', phone)]) {
    testWidgets('on a $name the preview grows with a picture and shows a side '
        'panel and four messages', (tester) async {
      await _open(tester, size: size);
      final plain = tester.getSize(byKey('theme-editor-preview')).height;
      await tester.pumpWidget(const SizedBox());
      await _open(tester, seed: _pictured, size: size);
      final stage = tester.getRect(byKey('theme-editor-preview'));
      expect(stage.height, greaterThan(plain + 40));
      Finder inStage(String text) => find.descendant(
        of: byKey('theme-editor-preview'),
        matching: find.text(text),
      );
      expect(inStage('general'), findsOneWidget);
      for (final time in ['9:36', '9:38', '9:41', '9:42']) {
        final at = tester.getRect(inStage(time));
        expect(at.top, greaterThanOrEqualTo(stage.top), reason: time);
        expect(at.bottom, lessThan(stage.bottom), reason: time);
      }
    });
  }
}
