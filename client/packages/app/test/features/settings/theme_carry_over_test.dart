// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an older version stored, one theme and one background for all of them,
/// becomes a light and a dark theme that carry their own picture: nothing is
/// lost, and it happens once.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/theme_carry_over.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/startup_restores.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';

const _picture = <String, Object>{
  oldBackgroundKey: true,
  oldBackgroundDimKey: 0.8,
  oldBackgroundVignetteKey: false,
  oldBackgroundBlurKey: 0.3,
};

/// An app started over what [stored] says, with the old picture file.
class _Start {
  _Start(this.pictures);

  final MemoryBackgroundImageStore pictures;

  late final container = ProviderContainer(
    overrides: [backgroundImageStoreProvider.overrideWithValue(pictures)],
  );

  ThemeSelection get selection => container.read(themeSelectionProvider);
  List<MyTheme> get mine => container.read(myThemesProvider);
  ThemeSlot get showing =>
      container.read(wornThemeProvider).showing(Brightness.dark);
}

Future<_Start> _start([MemoryBackgroundImageStore? pictures]) async {
  final start = _Start(pictures ?? MemoryBackgroundImageStore());
  addTearDown(start.container.dispose);
  await restoreStartupPreferences(start.container);
  return start;
}

Future<_Start> _startOver(Map<String, Object> stored) async {
  SharedPreferences.setMockInitialValues(stored);
  final pictures = MemoryBackgroundImageStore();
  await pictures.write(legacyBackgroundName, forestPicture);
  return _start(pictures);
}

void _expectOldTreatment(ThemeSlot slot) {
  expect(slot.picture, const KeptPicture(legacyBackgroundName));
  final t = slot.treatment!;
  expect((t.dim, t.vignette, t.blur), (0.8, false, 0.3));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a fresh install follows the Space and the device', () async {
    final start = await _startOver({});
    expect(start.selection.following, isTrue);
    expect(start.selection.mode, ThemeMode.system);
    expect(start.mine, isEmpty);
  });

  for (final choice in [
    AppThemeChoice.light,
    AppThemeChoice.softDark,
    AppThemeChoice.halloween,
  ]) {
    test('${choice.name} stays the theme, with no picture', () async {
      final start = await _startOver({themeChoiceKey: choice.name});
      final slot = start.showing;
      expect(slot.source, BuiltInThemeSource(choice));
      expect(slot.picture, isNull);
      expect(start.mine, isEmpty);
    });
  }

  test('whoever used Halloween before is still offered it', () async {
    final before = await _startOver({
      themeChoiceKey: 'halloween',
      themeSelectionKey: const ThemeSelection(following: false).toJsonText(),
    });
    expect(before.selection.dark.name, 'Dark');
    expect(before.selection.usedHalloween, isTrue);
    final never = await _startOver({themeChoiceKey: 'forest'});
    expect(never.selection.usedHalloween, isFalse);
  });

  test('Halloween keeps its webs', () async {
    final start = await _startOver({themeChoiceKey: 'halloween'});
    expect(start.showing.tokens.backdrop, AppBackdrop.halloweenWebs);
  });

  test(
    'a background on a built-in becomes an own theme that is worn',
    () async {
      final start = await _startOver({themeChoiceKey: 'forest', ..._picture});
      final own = start.mine.single;
      expect(own.document.name, 'My Forest');
      expect(own.document.colours['accent'], AppTokens.forest.accent);
      expect(start.showing.source, MineThemeSource(own.id));
      _expectOldTreatment(start.showing);
      expect(
        await start.pictures.read(legacyBackgroundName),
        forestPicture,
        reason: 'the picture stays where it was',
      );
    },
  );

  test(
    'a background with System is on both the light and the dark theme',
    () async {
      final start = await _startOver({themeChoiceKey: 'system', ..._picture});
      expect(start.mine.map((t) => t.document.name), ['My Light', 'My Dark']);
      expect(start.selection.mode, ThemeMode.system);
      _expectOldTreatment(start.selection.light);
      _expectOldTreatment(start.selection.dark);
    },
  );

  test('a background on an own theme goes into that theme', () async {
    final harbour = themeDoc('Harbour');
    final start = await _startOver({
      themeChoiceKey: 'custom',
      oldCustomThemeKey: harbour.toJsonText(),
      oldCustomThemeSourceKey: 'mine:h1',
      myThemesKey: '[{"id":"h1","theme":${harbour.toJsonText()}}]',
      ..._picture,
    });
    expect(start.mine.single.id, 'h1');
    expect(start.mine.single.document.name, 'Harbour');
    _expectOldTreatment(slotOfMine(start.mine.single));
    _expectOldTreatment(start.showing);
  });

  test('a Space theme that brought its picture stays that theme', () async {
    final pine = themeDoc('Pine', picture: treatment);
    final start = await _startOver({
      themeChoiceKey: 'custom',
      oldCustomThemeKey: pine.toJsonText(),
      oldCustomThemeSourceKey: 'space:t1',
      oldBackgroundFromKey: 'Pine',
      ..._picture,
    });
    expect(start.showing.source, const SpaceThemeSource('t1'));
    expect(start.mine, isEmpty, reason: 'nothing here was made by hand');
    _expectOldTreatment(start.showing);
  });

  test(
    'a background over the Space default is kept, worn on its own',
    () async {
      final start = await _startOver({
        oldSpaceDefaultThemeKey: themeDoc('Pine').toJsonText(),
        ..._picture,
      });
      expect(start.mine.single.document.name, 'My Pine');
      expect(start.selection.following, isFalse);
      _expectOldTreatment(start.showing);
    },
  );

  test('it happens once: a second start changes nothing', () async {
    final first = await _startOver({themeChoiceKey: 'forest', ..._picture});
    final id = first.mine.single.id;
    final second = await _start(first.pictures);
    expect(second.mine.map((t) => t.id), [id]);
    expect(second.showing.source, MineThemeSource(id));
  });

  test('a carried theme that was deleted does not come back', () async {
    final first = await _startOver({themeChoiceKey: 'forest', ..._picture});
    await ThemeGalleryActions(first.container).delete(
      ThemeEntry(
        kind: ThemeKind.mine,
        name: 'My Forest',
        slot: slotOfMine(first.mine.single),
      ),
    );
    final second = await _start(first.pictures);
    expect(second.mine, isEmpty);
    expect(
      second.showing.name,
      'My Forest',
      reason: 'whoever wears it keeps it',
    );
  });

  test('more than 50 own themes still leave room for the carried one', () async {
    final text = themeDoc('T').toJsonText();
    final start = await _startOver({
      themeChoiceKey: 'forest',
      myThemesKey:
          '[${[for (var i = 0; i < myThemesMax; i++) '{"id":"t$i","theme":$text}'].join(',')}]',
      ..._picture,
    });
    expect(start.mine, hasLength(myThemesMax + 1));
    _expectOldTreatment(start.showing);
  });
}
