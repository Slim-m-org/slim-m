// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The shell over a personal background picture, and the appearance pane that
/// sets it, at desktop and phone width in dark and light. PNGs are written
/// only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/voice/voice_snapshot_fixtures.dart'
    show SnapshotVoiceController;
import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _themes = ['dark', 'light', 'halloween', 'forest'];

/// The forest picture on both the light and the dark theme.
Future<List<Override>> _backgroundOverrides(WidgetTester tester) async {
  final bytes = File('test/fixtures/background_forest.png').readAsBytesSync();
  final store = MemoryBackgroundImageStore();
  await tester.runAsync(() => store.write('forest', bytes));
  ThemeSlot pictured(AppThemeChoice choice) => ThemeSlot(
    source: MineThemeSource(choice.name),
    document: builtInDocument(choice).copyWith(
      picture: const ThemePicture(
        dim: kBackgroundDefaultDim,
        vignette: true,
        blur: 0,
      ),
    ),
    picture: const KeptPicture('forest'),
  );
  final selection = ThemeSelection(
    following: false,
    light: pictured(AppThemeChoice.light),
    dark: pictured(AppThemeChoice.dark),
  );
  return [
    ...themesFixture(selection: selection),
    backgroundImageStoreProvider.overrideWithValue(store),
  ];
}

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in phoneAndDesktop) {
    testWidgets('channel over a background at $viewport', (tester) async {
      await renderSurfaceThemes(
        tester,
        '/channels/c-general',
        viewport,
        _themes,
        (t) => 'background-channel-$viewport-$t',
        overrides: await _backgroundOverrides(tester),
        afterSettle: (tester) async {
          await decodePictures(tester);
        },
      );
    });

    testWidgets('appearance with a background at $viewport', (tester) async {
      await renderSurfaceThemes(
        tester,
        '/settings',
        viewport,
        _themes,
        (t) => 'background-settings-$viewport-$t',
        overrides: [
          ...await _backgroundOverrides(tester),
          voiceControllerProvider.overrideWith(
            (ref) => SnapshotVoiceController(ref, const VoiceState()),
          ),
        ],
        afterSettle: (tester) async {
          await tester.tap(find.text('Appearance').first);
          await tester.pump();
          await decodePictures(tester);
        },
      );
    });
  }
}
